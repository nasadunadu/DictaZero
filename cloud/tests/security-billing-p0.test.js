const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

process.env.ADMIN_TOKEN = "p0-test-admin-secret";
process.env.JWT_SECRET = "p0-test-jwt-secret";

const { createApp, checkRateLimit, pruneRateWindows } = require("../server");

test("TypeZero Cloud P0 Security, Billing & Admin Contract Regression", async (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-p0-cloud-"));
  const dbPath = path.join(tmpDir, "cloud.sqlite");
  const { server, db, hashOtp, evaluateUserTrial } = await createApp(dbPath, {
    volcSpeechApiKey: "mock-volc-key",
    deepseekApiKey: "mock-ds-key",
  });

  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address();
  const base = `http://127.0.0.1:${port}`;
  const adminHeaders = {
    "x-admin-token": "p0-test-admin-secret",
    "Content-Type": "application/json",
  };

  t.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  await t.test("P0-1: early top-up at <=10% remaining resets denominator instead of polluting progress", () => {
    const { user } = db.upsertUserAndMaybeGrantTrial({
      id: "u-p0-1",
      email: "p01@example.com",
      deviceId: "dev-p0-1",
      platform: "macos",
      ip: "127.0.0.1",
    });
    const [firstCode, secondCode] = db.createVipRedeemCodes({ count: 2, amountCny: 5, note: "p01" });
    const r1 = db.redeemVipCode({ code: firstCode.code, userId: user.id });
    assert.equal(r1.ok, true);
    // Simulate 92% spent (8% remaining: 40,000 micro-CNY out of 500,000)
    db.exec("UPDATE users SET balance_micro_cny = 40000, trial_initial_micro_cny = 500000, total_used_micro_cny = 460000 WHERE id = ?", [user.id]);
    const r2 = db.redeemVipCode({ code: secondCode.code, userId: user.id });
    assert.equal(r2.ok, true);
    const trial = evaluateUserTrial(r2.user);
    assert.equal(r2.user.balance_micro_cny, 540000);
    assert.equal(r2.user.trial_initial_micro_cny, 540000);
    assert.equal(trial.remainingPercent, 100);
  });

  await t.test("P0-2: pruneRateWindows respects per-key 10m/1h windows instead of clearing at 2m", () => {
    const key = `p0_2_window_${Date.now()}`;
    const t0 = 1_700_000_000_000;
    assert.equal(checkRateLimit(key, 2, 3600_000, t0), true);
    assert.equal(checkRateLimit(key, 2, 3600_000, t0 + 1_000), true);
    assert.equal(checkRateLimit(key, 2, 3600_000, t0 + 2_000), false);
    // Prune after 5 minutes (> 2 min old GC bug) — must still block!
    pruneRateWindows(t0 + 5 * 60_000);
    assert.equal(checkRateLimit(key, 2, 3600_000, t0 + 5 * 60_000), false);
    // After full 1h window passes, slot opens cleanly
    pruneRateWindows(t0 + 3600_000 + 5_000);
    assert.equal(checkRateLimit(key, 2, 3600_000, t0 + 3600_000 + 5_000), true);
  });

  await t.test("P0-3: multibyte UTF-8 admin token returns 401 (no 500 RangeError) & OTP locks out after 5 wrong tries", async () => {
    // 20-char Latin-1 string ("é" = 1 UTF-16 code unit, 2 UTF-8 bytes => 40 bytes != 20 bytes)
    const multibyteToken = "\u00e9".repeat(20);
    assert.equal(multibyteToken.length, "p0-test-admin-secret".length);
    assert.notEqual(Buffer.byteLength(multibyteToken, "utf8"), Buffer.byteLength("p0-test-admin-secret", "utf8"));
    const adminRes = await fetch(`${base}/api/admin/overview`, {
      headers: { "x-admin-token": multibyteToken },
    });
    assert.equal(adminRes.status, 401);

    // Seed an active OTP and fail 5 times -> 6th attempt with the CORRECT code must still fail (locked out)
    const email = "otp-lock@example.com";
    const realCode = "654321";
    db.exec(
      "INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
      [email, hashOtp(email, realCode), "127.0.0.1", Date.now() + 600_000, Date.now()],
    );
    for (let i = 0; i < 5; i += 1) {
      const badRes = await fetch(`${base}/api/auth/email/verify`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email, code: "000000" }),
      });
      assert.equal(badRes.status, 401);
    }
    const afterLockRes = await fetch(`${base}/api/auth/email/verify`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email, code: realCode }),
    });
    assert.equal(afterLockRes.status, 401);
  });

  await t.test("P0-4 & Admin Safety: ban/unban, feishu config, monthlyUnlimited +5 grant, and idempotent approve", async () => {
    const { user } = db.upsertUserAndMaybeGrantTrial({
      id: "u-p0-4",
      email: "p04@example.com",
      deviceId: "dev-p0-4",
      platform: "macos",
      ip: "127.0.0.1",
    });

    // Ban using `banned` (and also verify legacy `ban` alias works)
    const banRes = await fetch(`${base}/api/admin/users/${user.id}/ban`, {
      method: "POST",
      headers: adminHeaders,
      body: JSON.stringify({ banned: true }),
    });
    assert.equal(banRes.status, 200);
    assert.equal((await banRes.json()).user.isBanned, true);

    const unbanRes = await fetch(`${base}/api/admin/users/${user.id}/ban`, {
      method: "POST",
      headers: adminHeaders,
      body: JSON.stringify({ ban: false }),
    });
    assert.equal(unbanRes.status, 200);
    assert.equal((await unbanRes.json()).user.isBanned, false);

    // Feishu config route saves secret cleanly
    const feishuRes = await fetch(`${base}/api/admin/feishu/config`, {
      method: "POST",
      headers: adminHeaders,
      body: JSON.stringify({ webhookUrl: "https://open.feishu.cn/open-apis/bot/v2/hook/test-p0", secret: "sec-123" }),
    });
    assert.equal(feishuRes.status, 200);
    const settings = db.getSettings();
    assert.equal(settings.feishuWebhookUrl, "https://open.feishu.cn/open-apis/bot/v2/hook/test-p0");
    assert.equal(settings.feishuWebhookSecret, "sec-123");

    // Monthly unlimited VIP granted +¥5 must NOT be downgraded to 30-day capped trial
    db.exec("UPDATE users SET trial_asr_quota_sec = 0, trial_llm_quota_count = 0, trial_expires_at = NULL, trial_granted = 1, balance_micro_cny = 200000 WHERE id = ?", [user.id]);
    const grantRes = await fetch(`${base}/api/admin/users/${user.id}/grant`, {
      method: "POST",
      headers: adminHeaders,
      body: JSON.stringify({ amountCny: 5, addDays: 0 }),
    });
    assert.equal(grantRes.status, 200);
    const grantedUser = db.findUserById(user.id);
    assert.equal(grantedUser.trial_asr_quota_sec, 0);
    assert.equal(grantedUser.trial_llm_quota_count, 0);
    assert.equal(grantedUser.trial_expires_at, null);

    // Idempotent VIP application approve: registered user receives quota once; unregistered application is rejected with 400
    const unregAppRow = db.createVipCodeApplication({
      deviceId: "dev-p0-unreg",
      userEmail: "",
      contact: "",
      occupation: "Guest",
      useCase: "Dictation",
      reason: "Unregistered test",
      kind: "monthly",
    });
    const unregApprove = await fetch(`${base}/api/admin/vip-applications/${unregAppRow.id}/approve`, {
      method: "POST",
      headers: adminHeaders,
      body: JSON.stringify({ amountCny: 5 }),
    });
    assert.equal(unregApprove.status, 400);

    const appRow = db.createVipCodeApplication({
      deviceId: "dev-p0-4",
      userEmail: "p04@example.com",
      contact: "p04@example.com",
      occupation: "Developer",
      useCase: "Dictation",
      reason: "Daily coding",
      kind: "monthly",
    });
    const firstApprove = await (await fetch(`${base}/api/admin/vip-applications/${appRow.id}/approve`, {
      method: "POST",
      headers: adminHeaders,
      body: JSON.stringify({ amountCny: 5 }),
    })).json();
    assert.equal(firstApprove.ok, true);
    assert.equal(firstApprove.autoRedeemed, true);
    const secondApprove = await (await fetch(`${base}/api/admin/vip-applications/${appRow.id}/approve`, {
      method: "POST",
      headers: adminHeaders,
      body: JSON.stringify({ amountCny: 5 }),
    })).json();
    assert.equal(secondApprove.ok, true);
    assert.equal(secondApprove.idempotent, true);
    assert.equal(secondApprove.vipCode.code, firstApprove.vipCode.code);
  });

  await t.test("TTL pruning clears stale OTPs, IP claims & >90d usage logs without touching fresh records", () => {
    const now = Date.now();
    const staleMs = now - 48 * 3600 * 1000;
    const staleIso = new Date(now - 100 * 86400 * 1000).toISOString();
    const freshIso = new Date(now - 60_000).toISOString();
    db.exec("INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)", ["old@x.com", "h", "1.1.1.1", staleMs, staleMs]);
    db.exec("INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)", ["new@x.com", "h", "1.1.1.1", now + 600_000, now]);
    db.exec("INSERT INTO usage_logs (user_id, email, service, model, units, cost_micro_cny, day_key, created_at) VALUES (?, ?, 'llm', 'm', 1, 1, '2025-01-01', ?)", ["u-old", "old@x.com", staleIso]);
    db.exec("INSERT INTO usage_logs (user_id, email, service, model, units, cost_micro_cny, day_key, created_at) VALUES (?, ?, 'llm', 'm', 1, 1, '2026-12-09', ?)", ["u-new", "new@x.com", freshIso]);
    db.pruneExpiredRecords(now);
    assert.equal(db.queryOne("SELECT COUNT(*) AS c FROM email_otps WHERE email = 'old@x.com'").c, 0);
    assert.equal(db.queryOne("SELECT COUNT(*) AS c FROM email_otps WHERE email = 'new@x.com'").c, 1);
    assert.equal(db.queryOne("SELECT COUNT(*) AS c FROM usage_logs WHERE user_id = 'u-old'").c, 0);
    assert.equal(db.queryOne("SELECT COUNT(*) AS c FROM usage_logs WHERE user_id = 'u-new'").c, 1);
  });
});
