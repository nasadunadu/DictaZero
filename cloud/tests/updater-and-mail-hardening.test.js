const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { describe, it } = require("node:test");

const {
  createApp,
  resolveAssetSha256,
  extractSha256FromDigest,
  createMailerTransportConfig,
  checkRateLimit,
  releaseRateLimit,
} = require("../server");

describe("Updater SHA-256 Resilience & Email OTP Hardening", () => {
  it("resolves asset SHA-256 via 5-tier priority chain and never poisons cached SHA on remote timeout", async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-sha-resilience-"));
    const localSha = "1".repeat(64);
    const digestSha = "2".repeat(64);
    const bodySha = "3".repeat(64);
    const remoteSha = "4".repeat(64);
    const prevSha = "5".repeat(64);

    try {
      const dmgName = "DictaZero-v0.7.5-macOS-arm64.dmg";
      fs.writeFileSync(path.join(tmpDir, `${dmgName}.sha256`), `${localSha}  ${dmgName}\n`, "utf8");

      // Tier 1: Local ECS sidecar wins with zero remote call
      let remoteCalls = 0;
      const tier1 = await resolveAssetSha256({
        downloadsDir: tmpDir,
        asset: { name: dmgName, digest: `sha256:${digestSha}` },
        shaAsset: { browser_download_url: "https://example.invalid/sha" },
        releaseBody: `SHA-256: ${bodySha}`,
        readShaAssetFn: async () => {
          remoteCalls += 1;
          return remoteSha;
        },
        prevSameTagSha: prevSha,
      });
      assert.equal(tier1, localSha);
      assert.equal(remoteCalls, 0);

      // Tier 2: GitHub API asset.digest wins when local sidecar absent
      const tier2 = await resolveAssetSha256({
        downloadsDir: tmpDir,
        asset: { name: "DictaZero-v0.7.6-macOS-arm64.dmg", digest: `sha256:${digestSha}` },
        shaAsset: { browser_download_url: "https://example.invalid/sha" },
        releaseBody: `SHA-256: ${bodySha}`,
        readShaAssetFn: async () => {
          remoteCalls += 1;
          return remoteSha;
        },
        prevSameTagSha: prevSha,
      });
      assert.equal(tier2, digestSha);
      assert.equal(remoteCalls, 0);

      // Tier 3: Release body fallback
      const tier3 = await resolveAssetSha256({
        downloadsDir: tmpDir,
        asset: { name: "DictaZero-v0.7.6-macOS-arm64.dmg" },
        shaAsset: { browser_download_url: "https://example.invalid/sha" },
        releaseBody: `macOS checksum ${bodySha}`,
        readShaAssetFn: async () => {
          remoteCalls += 1;
          return remoteSha;
        },
        prevSameTagSha: prevSha,
      });
      assert.equal(tier3, bodySha);
      assert.equal(remoteCalls, 0);

      // Tier 4: Remote sidecar fetch fallback
      const tier4 = await resolveAssetSha256({
        downloadsDir: tmpDir,
        asset: { name: "DictaZero-v0.7.6-macOS-arm64.dmg" },
        shaAsset: { browser_download_url: "https://example.invalid/sha" },
        releaseBody: "no hash here",
        readShaAssetFn: async () => {
          remoteCalls += 1;
          return `${remoteSha}  file.dmg`;
        },
        prevSameTagSha: prevSha,
      });
      assert.equal(tier4, remoteSha);
      assert.equal(remoteCalls, 1);

      // Tier 5: Remote fetch timed out ("") -> preserve previous valid same-tag SHA instead of poisoning cache
      const tier5 = await resolveAssetSha256({
        downloadsDir: tmpDir,
        asset: { name: "DictaZero-v0.7.6-macOS-arm64.dmg" },
        shaAsset: { browser_download_url: "https://example.invalid/sha" },
        releaseBody: "no hash here",
        readShaAssetFn: async () => "",
        prevSameTagSha: prevSha,
      });
      assert.equal(tier5, prevSha);
      assert.equal(extractSha256FromDigest("sha256:invalid"), "");
    } finally {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it("configures SMTP transport with forced IPv4, pooling, and bounded timeouts", () => {
    const cfg = createMailerTransportConfig({
      SMTP_HOST: "smtp.gmail.com",
      SMTP_PORT: "465",
      SMTP_USER: "bot@example.com",
      SMTP_PASS: "app-pass",
    });
    assert.ok(cfg);
    assert.equal(cfg.family, 4);
    assert.equal(cfg.secure, true);
    assert.equal(cfg.pool, true);
    assert.equal(cfg.connectionTimeout, 8000);
    assert.equal(cfg.greetingTimeout, 8000);
    assert.equal(cfg.socketTimeout, 12000);
    assert.equal(createMailerTransportConfig({ SMTP_HOST: "smtp.gmail.com" }), null);
  });

  it("retries transient SMTP error once, and rolls back 60s email cooldown on hard failure so user can retry immediately", async () => {
    const tmpDb = path.join(os.tmpdir(), `tz-mail-hardening-${Date.now()}.sqlite`);
    let attempts = 0;
    let shouldFailHard = true;
    const mockMailer = {
      async sendMail() {
        attempts += 1;
        if (shouldFailHard) {
          const e = new Error("ETIMEDOUT");
          e.code = "ETIMEDOUT";
          throw e;
        }
        // Fail first attempt, succeed on automatic retry
        if (attempts === 3) {
          const e = new Error("ECONNRESET");
          e.code = "ECONNRESET";
          throw e;
        }
        return { messageId: "mock-ok" };
      },
    };

    const { app, db } = await createApp(tmpDb, { mailer: mockMailer });
    const server = await new Promise((resolve) => {
      const s = app.listen(0, "127.0.0.1", () => resolve(s));
    });
    const base = `http://127.0.0.1:${server.address().port}`;
    const email = `retry-test-${Date.now()}@gmail.com`;

    try {
      // 1. Both primary and retry fail -> returns 502 AND releases otp_email cooldown
      const r1 = await fetch(`${base}/api/auth/email/send-code`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email }),
      });
      assert.equal(r1.status, 502);
      assert.equal(attempts, 2);

      // Undelivered OTP must be marked used=1 so stale codes cannot accumulate as active
      const activeOtp = db.queryOne("SELECT COUNT(*) AS cnt FROM email_otps WHERE email = ? AND used = 0", [email]);
      assert.equal(Number(activeOtp.cnt), 0);

      // 2. User immediately retries (<1s later): MUST NOT hit 429; transient first failure retries and succeeds!
      shouldFailHard = false;
      const r2 = await fetch(`${base}/api/auth/email/send-code`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email }),
      });
      assert.equal(r2.status, 200);
      assert.equal(attempts, 4);

      // 3. Subsequent immediate request after a REAL success IS properly rate-limited (429)
      const r3 = await fetch(`${base}/api/auth/email/send-code`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email }),
      });
      assert.equal(r3.status, 429);

      // Direct unit check on releaseRateLimit helper
      const rlKey = `unit_release_${Date.now()}`;
      assert.equal(checkRateLimit(rlKey, 1, 60_000, 1000), true);
      assert.equal(checkRateLimit(rlKey, 1, 60_000, 1001), false);
      releaseRateLimit(rlKey);
      assert.equal(checkRateLimit(rlKey, 1, 60_000, 1002), true);
    } finally {
      server.close();
      fs.rmSync(tmpDb, { force: true });
    }
  });
});
