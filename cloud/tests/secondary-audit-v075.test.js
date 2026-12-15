"use strict";

const { describe, it } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const { WebSocketServer, WebSocket } = require("ws");

process.env.ADMIN_TOKEN = "secondary-audit-admin-token";
process.env.JWT_SECRET = "secondary-audit-jwt-secret";

const { CloudDB } = require("../db");
const { createApp } = require("../server");

describe("Secondary Audit v0.7.5 — Cloud Accounting, Pruning, Mail, SSE/WS & Privacy Hardening", () => {
  it("preserves <35d ip_trial_claims integer timestamps and never rolls back cumulative budget across 90d pruning or restart", async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-audit-db-"));
    const dbFile = path.join(tmpDir, "audit.sqlite");
    try {
      const db = await new CloudDB(dbFile).init();
      const now = Date.now();

      // 1. Codex Reproduction 4.2a: 0d, 1d, 40d ip_trial_claims -> must leave exact 2 rows (NOT 0!)
      db.exec("INSERT INTO ip_trial_claims (ip, user_id, created_at) VALUES (?, ?, ?)", ["198.51.100.8", "u1", now]);
      db.exec("INSERT INTO ip_trial_claims (ip, user_id, created_at) VALUES (?, ?, ?)", ["198.51.100.8", "u2", now - 86400 * 1000]);
      db.exec("INSERT INTO ip_trial_claims (ip, user_id, created_at) VALUES (?, ?, ?)", ["198.51.100.8", "u3", now - 40 * 86400 * 1000]);

      // 2. Codex Reproduction 4.2b: Budget cap ¥1,000 (100,000,000 micro-CNY); 91d ago ¥999.999 + 1d ago ¥0.001
      db.updateSettings({ totalBudgetMicroCny: 100_000_000, dailyBudgetMicroCny: 5_000_000 });
      const iso91d = new Date(now - 91 * 86400 * 1000).toISOString();
      const iso1d = new Date(now - 1 * 86400 * 1000).toISOString();
      db.exec(
        "INSERT INTO usage_logs (user_id, email, service, model, units, cost_micro_cny, created_at, day_key) VALUES (?, ?, 'llm', 'ds', 100, ?, ?, '2026-01-01')",
        ["u-hist", "hist@example.com", 99_999_900, iso91d],
      );
      db.exec(
        "INSERT INTO usage_logs (user_id, email, service, model, units, cost_micro_cny, created_at, day_key) VALUES (?, ?, 'llm', 'ds', 100, ?, ?, '2026-04-01')",
        ["u-recent", "rec@example.com", 100, iso1d],
      );

      const beforePrune = db.getBudgetSnapshot();
      assert.equal(beforePrune.totalSpentMicroCny, 100_000_000);
      assert.equal(beforePrune.withinBudget, false);

      db.pruneExpiredRecords(now);
      db.flushSync();

      const remainingClaims = db.queryOne("SELECT COUNT(*) AS cnt FROM ip_trial_claims WHERE ip = '198.51.100.8'");
      assert.equal(Number(remainingClaims.cnt), 2, "Recent <35d integer ip_trial_claims must survive pruning");

      const remainingLogs = db.queryOne("SELECT COUNT(*) AS cnt FROM usage_logs");
      assert.equal(Number(remainingLogs.cnt), 1, ">90d usage_logs detail row should be pruned");

      const afterPrune = db.getBudgetSnapshot();
      assert.equal(afterPrune.totalSpentMicroCny, 100_000_000, "Cumulative total spend must NOT roll back after pruning");
      assert.equal(afterPrune.withinBudget, false, "Total budget circuit breaker must stay tripped after pruning");

      // Persist & reload fresh CloudDB instance -> cumulative spend & setSetting/getSetting survive restart!
      db.setSetting("cached_version_manifest_json", JSON.stringify({ ok: true, version: "0.7.5" }));
      db.flushSync();
      const reloaded = await new CloudDB(dbFile).init();
      const afterRestart = reloaded.getBudgetSnapshot();
      assert.equal(afterRestart.totalSpentMicroCny, 100_000_000);
      assert.equal(afterRestart.withinBudget, false);
      assert.deepEqual(JSON.parse(reloaded.getSetting("cached_version_manifest_json", "{}")), { ok: true, version: "0.7.5" });
      reloaded.close();
      db.close();
    } finally {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it("checks mailer availability BEFORE OTP write/cooldown and skips retry on permanent 5xx SMTP rejection", async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-audit-mail-"));
    const dbFile = path.join(tmpDir, "mail.sqlite");
    let sendCalls = 0;

    // 1. Unconfigured mailer (mailer: null) -> 503 with ZERO unused OTP rows and ZERO email cooldown lockout
    const unconfigured = await createApp(dbFile, { mailer: null });
    await new Promise((r) => unconfigured.server.listen(0, "127.0.0.1", r));
    const base1 = `http://127.0.0.1:${unconfigured.server.address().port}`;
    const email = "audit-otp-check@gmail.com";

    try {
      const r503 = await fetch(`${base1}/api/auth/email/send-code`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email }),
      });
      assert.equal(r503.status, 503);
      const otpRows = unconfigured.db.queryOne("SELECT COUNT(*) AS cnt FROM email_otps WHERE email = ?", [email]);
      assert.equal(Number(otpRows.cnt), 0, "mailer=null must not insert orphan unused OTP records");
    } finally {
      await new Promise((r) => unconfigured.server.close(r));
      unconfigured.db.close();
    }

    // 2. Permanent 550 mailbox rejection -> must NOT retry (1 call only) and must release cooldown
    const permanentFailMailer = {
      async sendMail() {
        sendCalls += 1;
        const err = new Error("Mailbox unavailable");
        err.responseCode = 550;
        throw err;
      },
    };
    const configured = await createApp(dbFile, { mailer: permanentFailMailer });
    await new Promise((r) => configured.server.listen(0, "127.0.0.1", r));
    const base2 = `http://127.0.0.1:${configured.server.address().port}`;
    try {
      const r502 = await fetch(`${base2}/api/auth/email/send-code`, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ email }),
      });
      assert.equal(r502.status, 502);
      assert.equal(sendCalls, 1, "Permanent 5xx SMTP failure must not wastefully retry");
    } finally {
      await new Promise((r) => configured.server.close(r));
      configured.db.close();
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it("unifies streaming & non-streaming token cost across split TCP chunks, enforces stream idle timeout, anonymizes anon-* telemetry, and skips failed-upstream ASR billing", async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-audit-relay-"));
    let mode = "split_usage";

    const upstreamServer = http.createServer((req, res) => {
      if (req.url === "/v1/chat/completions") {
        let raw = "";
        req.on("data", (c) => { raw += c; });
        req.on("end", () => {
          const body = JSON.parse(raw || "{}");
          if (!body.stream) {
            res.writeHead(200, { "Content-Type": "application/json" });
            res.end(JSON.stringify({
              choices: [{ message: { content: "统一计价终稿" } }],
              usage: { prompt_tokens: 1000, completion_tokens: 200, total_tokens: 1200 },
            }));
            return;
          }
          if (mode === "stalled_body") {
            res.writeHead(200, { "Content-Type": "text/event-stream" });
            res.write('data: {"choices":[{"delta":{"content":"半途卡死"}}]}\n\n');
            // Intentionally never end response -> must trigger gateway streamIdleTimeoutMs!
            return;
          }
          res.writeHead(200, { "Content-Type": "text/event-stream" });
          res.write('data: {"choices":[{"delta":{"content":"统一计价终稿"}}]}\n\n');
          // Deliberately split the usage JSON frame across 4 tiny TCP chunks!
          const usageLine = 'data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":200,"total_tokens":1200}}\n\ndata: [DONE]\n\n';
          res.write(usageLine.slice(0, 19));
          setTimeout(() => {
            res.write(usageLine.slice(19, 44));
            setTimeout(() => {
              res.write(usageLine.slice(44, 71));
              setTimeout(() => res.end(usageLine.slice(71)), 8);
            }, 8);
          }, 8);
        });
      }
    });

    const upstreamWss = new WebSocketServer({ server: upstreamServer, path: "/sauc" });
    upstreamWss.on("connection", (ws) => {
      // Simulate upstream Volcengine internal failure (1011) with 0 frames returned
      ws.close(1011, "Upstream crash before frame");
    });

    await new Promise((r) => upstreamServer.listen(0, "127.0.0.1", r));
    const upPort = upstreamServer.address().port;

    const gw = await createApp(path.join(tmpDir, "gw.sqlite"), {
      volcSpeechApiKey: "mock-volc",
      deepseekApiKey: "mock-ds",
      deepseekBaseUrl: `http://127.0.0.1:${upPort}/v1`,
      upstreamAsrWsUrl: `ws://127.0.0.1:${upPort}/sauc`,
      llmStreamIdleTimeoutMs: 120,
    });
    await new Promise((r) => gw.server.listen(0, "127.0.0.1", r));
    const gwPort = gw.server.address().port;
    const base = `http://127.0.0.1:${gwPort}`;

    try {
      const { user } = gw.db.upsertUserAndMaybeGrantTrial({
        id: "u-audit-1",
        email: "audit@example.com",
        deviceId: "dev-audit-known",
        platform: "macos",
        ip: "203.0.113.77",
      });
      const token = gw.signJwt({ uid: user.id, email: user.email });

      // 1. Non-streaming vs split-chunk streaming cost parity (both 1000*0.025 + 200*0.25 = 75 micro-CNY!)
      const rNonStream = await fetch(`${base}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: false, messages: [{ role: "user", content: "<raw_speech>测试计费一致性</raw_speech>" }] }),
      });
      assert.equal(rNonStream.status, 200);

      const rStream = await fetch(`${base}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>测试计费一致性</raw_speech>" }] }),
      });
      assert.equal(rStream.status, 200);
      await rStream.text();

      const logs = gw.db.queryAll("SELECT cost_micro_cny, units FROM usage_logs WHERE user_id = ? ORDER BY id ASC", [user.id]);
      assert.equal(logs.length, 2);
      assert.equal(Number(logs[0].cost_micro_cny), 75);
      assert.equal(Number(logs[1].cost_micro_cny), 75, "Split-chunk streaming SSE must compute identical 75 micro-CNY cost");
      assert.equal(Number(logs[1].units), 1200);

      // 2. Stalled SSE body aborts via streamIdleTimeoutMs (120ms) and releases concurrency slot
      mode = "stalled_body";
      const t0 = Date.now();
      const rStalled = await fetch(`${base}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>测试流空闲超时</raw_speech>" }] }),
      });
      await rStalled.text().catch(() => {});
      const elapsed = Date.now() - t0;
      assert.ok(elapsed < 1500, `Stalled stream should abort promptly via idle watchdog (took ${elapsed}ms)`);

      // Verify concurrency slot was released by running a clean request immediately after
      mode = "split_usage";
      const rAfterStall = await fetch(`${base}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: false, messages: [{ role: "user", content: "<raw_speech>恢复正常</raw_speech>" }] }),
      });
      assert.equal(rAfterStall.status, 200);

      // 3. Anonymous telemetry (`anonymous: true` / `anon-*`) never links user_id or user_email
      const diagRes = await fetch(`${base}/api/telemetry/diagnostics`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          deviceId: "anon-ephemeral1234",
          anonymous: true,
          events: [{ ts: Date.now(), mode: "dictate", asrRawChars: 5, finalChars: 5, e2eMs: 180, landed: true }],
        }),
      });
      assert.equal(diagRes.status, 200);
      const diagRow = gw.db.queryOne("SELECT user_id, user_email FROM diagnostic_events ORDER BY id DESC LIMIT 1");
      assert.equal(diagRow.user_id, "");
      assert.equal(diagRow.user_email, "");

      // 4. Failed upstream ASR WS (1011 with 0 frames) bills ZERO balance and ZERO ASR seconds
      const userBeforeWs = gw.db.findUserById(user.id);
      const ws = new WebSocket(`ws://127.0.0.1:${gwPort}/api/asr/ws`, {
        headers: { Authorization: `Bearer ${token}` },
      });
      await new Promise((resolve) => {
        ws.on("close", resolve);
        ws.on("error", resolve);
      });
      await new Promise((r) => setTimeout(r, 40));
      const userAfterWs = gw.db.findUserById(user.id);
      assert.equal(Number(userAfterWs.balance_micro_cny), Number(userBeforeWs.balance_micro_cny));
      assert.equal(Number(userAfterWs.asr_seconds_used), Number(userBeforeWs.asr_seconds_used));
    } finally {
      for (const c of upstreamWss.clients) c.terminate();
      upstreamWss.close();
      gw.server.closeAllConnections?.();
      upstreamServer.closeAllConnections?.();
      await Promise.all([
        new Promise((r) => gw.server.close(r)),
        new Promise((r) => upstreamServer.close(r)),
      ]);
      gw.db.close();
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it("skips ASR billing when upstream returns Volcengine 0x0F binary error frame and throttles /api/version?sync=1 GitHub API calls", async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-audit-r2-"));
    let ghLatestHits = 0;
    let serveValidSha = false;

    const mockUpstream = http.createServer((req, res) => {
      if (req.url.startsWith("/repos/") && req.url.endsWith("/releases/latest")) {
        ghLatestHits += 1;
        const macSha = serveValidSha ? "a".repeat(64) : "";
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({
          tag_name: "v0.7.5",
          name: "DictaZero v0.7.5",
          body: macSha ? `SHA256: ${macSha}` : "Release uploading...",
          html_url: "https://github.com/example/releases/tag/v0.7.5",
          assets: [
            {
              name: "TypeZero-v0.7.5-macOS-arm64.dmg",
              size: 123456,
              browser_download_url: "https://github.com/example/TypeZero-v0.7.5-macOS-arm64.dmg",
              ...(macSha ? { digest: `sha256:${macSha}` } : {}),
            },
            {
              name: "TypeZero-v0.7.5-Windows-x64-setup.exe",
              size: 234567,
              browser_download_url: "https://github.com/example/TypeZero-v0.7.5-Windows-x64-setup.exe",
              digest: "sha256:" + "b".repeat(64),
            },
          ],
        }));
        return;
      }
      res.writeHead(404);
      res.end();
    });

    const errFrameWss = new WebSocketServer({ server: mockUpstream, path: "/sauc-errframe" });
    errFrameWss.on("connection", (ws) => {
      // Volcengine Seed-ASR binary error frame: byte0=0x11, byte1=(0x0F << 4)=0xF0, byte2=0x10, byte3=0x00, len=4, payload="auth"
      const volcErrorPacket = Buffer.from([0x11, 0xf0, 0x10, 0x00, 0x00, 0x00, 0x00, 0x04, 0x61, 0x75, 0x74, 0x68]);
      ws.send(volcErrorPacket, { binary: true });
      setTimeout(() => ws.close(1000, "Normal closure after error packet"), 15);
    });

    await new Promise((r) => mockUpstream.listen(0, "127.0.0.1", r));
    const upPort = mockUpstream.address().port;

    let fakeClock = { now: 1_700_000_000_000 };
    const gw = await createApp(path.join(tmpDir, "r2.sqlite"), {
      volcSpeechApiKey: "mock-volc",
      upstreamAsrWsUrl: `ws://127.0.0.1:${upPort}/sauc-errframe`,
      githubApiBaseUrl: `http://127.0.0.1:${upPort}`,
      versionForceRefreshMinIntervalMs: 65_000,
      versionEmptyShaRefreshMinIntervalMs: 10_000,
      nowFn: () => fakeClock.now,
    });
    await new Promise((r) => gw.server.listen(0, "127.0.0.1", r));
    const gwPort = gw.server.address().port;
    const base = `http://127.0.0.1:${gwPort}`;

    try {
      // 1a. When cached manifest lacks macOS SHA-256, sync=1 enforces 10s short cooldown, then self-heals after 10s
      const vrEmpty = await fetch(`${base}/api/version?sync=1&refresh=1`);
      assert.equal(vrEmpty.status, 200);
      assert.equal((await vrEmpty.json()).macos.sha256, "");
      assert.equal(ghLatestHits, 1);

      fakeClock.now += 10_500;
      serveValidSha = true;
      for (let i = 0; i < 5; i += 1) {
        const vr = await fetch(`${base}/api/version?sync=1&refresh=1`);
        assert.equal(vr.status, 200);
        const vj = await vr.json();
        assert.equal(vj.version, "0.7.5");
        assert.equal(vj.macos.sha256, "a".repeat(64));
      }
      assert.equal(ghLatestHits, 2, "Once valid SHA-256 is cached, repeated sync=1&refresh=1 calls within 65s cooldown are throttled");

      // 2. Upstream Volcengine 0x0F binary error frame followed by 1000 close must NOT deduct user balance
      const { user } = gw.db.upsertUserAndMaybeGrantTrial({
        id: "u-errframe-1",
        email: "errframe@example.com",
        deviceId: "dev-errframe-1",
        platform: "macos",
        ip: "198.51.100.99",
      });
      const token = gw.signJwt({ uid: user.id, email: user.email });
      const before = gw.db.findUserById(user.id);

      const clientWs = new WebSocket(`ws://127.0.0.1:${gwPort}/api/asr/ws`, {
        headers: { Authorization: `Bearer ${token}` },
      });
      let receivedErrorFrame = false;
      clientWs.on("message", (data, isBin) => {
        if (isBin && Buffer.isBuffer(data) && (data[1] >> 4) === 0x0f) {
          receivedErrorFrame = true;
        }
      });
      await new Promise((resolve) => {
        clientWs.on("close", resolve);
        clientWs.on("error", resolve);
      });
      await new Promise((r) => setTimeout(r, 40));

      const after = gw.db.findUserById(user.id);
      assert.equal(receivedErrorFrame, true);
      assert.equal(Number(after.balance_micro_cny), Number(before.balance_micro_cny), "0x0F error frame must not bill user");
      assert.equal(Number(after.asr_seconds_used), Number(before.asr_seconds_used));
    } finally {
      for (const c of errFrameWss.clients) c.terminate();
      errFrameWss.close();
      gw.server.closeAllConnections?.();
      mockUpstream.closeAllConnections?.();
      await Promise.all([
        new Promise((r) => gw.server.close(r)),
        new Promise((r) => mockUpstream.close(r)),
      ]);
      gw.db.close();
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  it("enforces 10s empty-SHA cooldown, x-ratelimit-reset 403 backoff, 15s->30s timeout exponential backoff, and stale-cache storm suppression", async () => {
    const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-audit-r4-"));
    let nowMs = 1_710_000_000_000;
    let ghHits = 0;
    let mockMode = "empty_sha"; // "empty_sha" | "valid_sha" | "rate_limit_403" | "timeout_hang" | "http_502"
    let rateResetEpochSec = 0;
    const hungSockets = new Set();

    const buildReleaseJson = (shaHex) => ({
      tag_name: "v0.7.5",
      name: "DictaZero v0.7.5",
      body: shaHex ? `SHA256: ${shaHex}` : "Uploading...",
      html_url: "https://github.com/example/releases/tag/v0.7.5",
      assets: [
        {
          name: "TypeZero-v0.7.5-macOS-arm64.dmg",
          size: 123456,
          browser_download_url: "https://github.com/example/TypeZero-v0.7.5-macOS-arm64.dmg",
          ...(shaHex ? { digest: `sha256:${shaHex}` } : {}),
        },
        {
          name: "TypeZero-v0.7.5-Windows-x64-setup.exe",
          size: 234567,
          browser_download_url: "https://github.com/example/TypeZero-v0.7.5-Windows-x64-setup.exe",
          digest: "sha256:" + "b".repeat(64),
        },
      ],
    });

    const ghMock = http.createServer((req, res) => {
      if (!req.url.startsWith("/repos/") || !req.url.endsWith("/releases/latest")) {
        res.writeHead(404);
        res.end();
        return;
      }
      ghHits += 1;
      if (mockMode === "empty_sha") {
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify(buildReleaseJson("")));
      } else if (mockMode === "valid_sha") {
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify(buildReleaseJson("c".repeat(64))));
      } else if (mockMode === "rate_limit_403") {
        res.writeHead(403, {
          "Content-Type": "application/json",
          "x-ratelimit-remaining": "0",
          "x-ratelimit-reset": String(rateResetEpochSec),
        });
        res.end(JSON.stringify({ message: "API rate limit exceeded" }));
      } else if (mockMode === "timeout_hang") {
        hungSockets.add(res);
        req.on("close", () => hungSockets.delete(res));
      } else {
        res.writeHead(502, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ message: "Bad Gateway" }));
      }
    });

    await new Promise((r) => ghMock.listen(0, "127.0.0.1", r));
    const ghPort = ghMock.address().port;

    const gw1 = await createApp(path.join(tmpDir, "gw1.sqlite"), {
      githubApiBaseUrl: `http://127.0.0.1:${ghPort}`,
      versionForceRefreshMinIntervalMs: 65_000,
      versionEmptyShaRefreshMinIntervalMs: 10_000,
      githubFetchTimeoutMs: 70,
      nowFn: () => nowMs,
    });
    await new Promise((r) => gw1.server.listen(0, "127.0.0.1", r));
    const base1 = `http://127.0.0.1:${gw1.server.address().port}`;

    // Separate cold-cache instance for pure network timeout exponential backoff test (B.3 #3)
    let nowColdMs = 1_720_000_000_000;
    let coldHits = 0;
    const coldGhMock = http.createServer((req, res) => {
      coldHits += 1;
      hungSockets.add(res);
      req.on("close", () => hungSockets.delete(res));
    });
    await new Promise((r) => coldGhMock.listen(0, "127.0.0.1", r));
    const gwCold = await createApp(path.join(tmpDir, "cold.sqlite"), {
      githubApiBaseUrl: `http://127.0.0.1:${coldGhMock.address().port}`,
      githubFetchTimeoutMs: 60,
      nowFn: () => nowColdMs,
    });
    await new Promise((r) => gwCold.server.listen(0, "127.0.0.1", r));
    const baseCold = `http://127.0.0.1:${gwCold.server.address().port}`;

    try {
      // B.3 #1: Empty SHA short cooldown (5 calls within 10s -> 1 GitHub request; +10s -> 2nd GitHub request)
      mockMode = "empty_sha";
      for (let i = 0; i < 5; i += 1) {
        nowMs += 1_000;
        const r = await fetch(`${base1}/api/version?sync=1&refresh=1`);
        assert.equal(r.status, 200);
        assert.equal((await r.json()).macos.sha256, "");
      }
      assert.equal(ghHits, 1, "Empty-SHA manifest must throttle sync=1 to 1 request per 10s window");

      nowMs += 10_000;
      const rAfter10s = await fetch(`${base1}/api/version?sync=1&refresh=1`);
      assert.equal(rAfter10s.status, 200);
      assert.equal(ghHits, 2, "Advancing clock by 10s must allow exactly 1 retry for empty-SHA manifest");

      // Populate valid SHA-256 (#5 regression parity: enters 65s cooldown)
      nowMs += 10_500;
      mockMode = "valid_sha";
      const rValid = await fetch(`${base1}/api/version?sync=1&refresh=1`);
      assert.equal((await rValid.json()).macos.sha256, "c".repeat(64));
      assert.equal(ghHits, 3);

      // B.3 #2: 403 Rate-limit backoff honoring x-ratelimit-reset (+600s): 20 mixed requests hit GitHub 0 extra times & serve cached 200
      nowMs += 70_000;
      mockMode = "rate_limit_403";
      rateResetEpochSec = Math.floor((nowMs + 600_000) / 1000);
      const rFirst403 = await fetch(`${base1}/api/version?sync=1&refresh=1`);
      assert.equal(rFirst403.status, 200);
      assert.equal(ghHits, 4);

      for (let i = 0; i < 20; i += 1) {
        nowMs += 20_000; // Advances up to +400s (still < +600s reset, and well past 5-min TTL!)
        const q = i % 2 === 0 ? "?sync=1&refresh=1" : "";
        const r = await fetch(`${base1}/api/version${q}`);
        assert.equal(r.status, 200);
        assert.equal((await r.json()).version, "0.7.5");
      }
      assert.equal(ghHits, 4, "20 mixed requests during x-ratelimit-reset window must make 0 GitHub requests");

      // Advance past x-ratelimit-reset -> allows 1 fresh GitHub request
      nowMs = rateResetEpochSec * 1000 + 2_000;
      mockMode = "valid_sha";
      const rPostReset = await fetch(`${base1}/api/version?sync=1`);
      assert.equal(rPostReset.status, 200);
      assert.equal(ghHits, 5);

      // B.3 #4: Expired cache (>5 min TTL) + upstream failure -> 10 ordinary /api/version requests make ONLY 1 upstream attempt
      nowMs += 6 * 60_000;
      mockMode = "http_502";
      for (let i = 0; i < 10; i += 1) {
        const r = await fetch(`${base1}/api/version`);
        assert.equal(r.status, 200);
        await new Promise((resolve) => setTimeout(resolve, 15));
      }
      assert.equal(ghHits, 6, "10 stale-cache requests during failure backoff must trigger only 1 upstream refresh");

      // B.3 #3: Network timeout exponential backoff (1st failure -> 15s quiet; 2nd failure -> 30s quiet)
      const c1 = await fetch(`${baseCold}/api/version?sync=1`);
      assert.equal(c1.status, 502);
      assert.equal(coldHits, 1);

      nowColdMs += 10_000; // < 15s
      await fetch(`${baseCold}/api/version?sync=1`);
      await fetch(`${baseCold}/api/version`);
      assert.equal(coldHits, 1, "No retry allowed within 15s after 1st timeout");

      nowColdMs += 6_000; // +16s >= 15s -> 2nd attempt fails, backoff escalates to 30s!
      const c2 = await fetch(`${baseCold}/api/version?sync=1`);
      assert.equal(c2.status, 502);
      assert.equal(coldHits, 2);

      nowColdMs += 25_000; // < 30s after 2nd failure
      await fetch(`${baseCold}/api/version?sync=1`);
      await fetch(`${baseCold}/api/version`);
      assert.equal(coldHits, 2, "No retry allowed within 30s after 2nd consecutive timeout");

      nowColdMs += 6_000; // +31s >= 30s -> 3rd attempt allowed
      await fetch(`${baseCold}/api/version?sync=1`);
      assert.equal(coldHits, 3);
    } finally {
      for (const res of hungSockets) {
        try { res.destroy(); } catch {}
      }
      gw1.server.closeAllConnections?.();
      gwCold.server.closeAllConnections?.();
      ghMock.closeAllConnections?.();
      coldGhMock.closeAllConnections?.();
      await Promise.all([
        new Promise((r) => gw1.server.close(r)),
        new Promise((r) => gwCold.server.close(r)),
        new Promise((r) => ghMock.close(r)),
        new Promise((r) => coldGhMock.close(r)),
      ]);
      gw1.db.close();
      gwCold.db.close();
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });
});
