"use strict";

const { describe, it, before, after } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const { WebSocket } = require("ws");

process.env.ADMIN_TOKEN = "auth-refresh-test-admin";
process.env.JWT_SECRET = "auth-refresh-test-jwt-secret";

const {
  createApp,
  signJwt,
  verifyJwt,
  verifyJwtDetailed,
  resolveJwtTtlSec,
  resolveJwtRefreshRemainingSec,
} = require("../server");

function decodeJwtPayload(token) {
  const parts = String(token || "").split(".");
  assert.equal(parts.length, 3, "JWT should have 3 dot-separated parts");
  return JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8"));
}

function connectWsExpectReject(url, headers = {}) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(url, { headers });
    let settled = false;
    ws.once("open", () => {
      if (settled) return;
      settled = true;
      ws.close();
      reject(new Error("Expected WS upgrade rejection, but connection opened"));
    });
    ws.once("unexpected-response", (_req, res) => {
      if (settled) return;
      settled = true;
      const statusCode = res.statusCode;
      const respHeaders = { ...res.headers };
      res.resume();
      res.once("end", () => resolve({ statusCode, headers: respHeaders }));
    });
    ws.once("error", (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    });
  });
}

describe("TypeZero Cloud — 90d JWT TTL, Sliding Refresh, /api/auth/refresh & Structured 401", () => {
  let tmpDir;
  let primaryServer;
  let backupServer;
  let gw;
  let baseUrl;
  let wsBaseUrl;
  let primaryMode = "fast_sse";
  let backupMode = "fast_sse";
  let pendingPrimaryResponses = [];

  before(async () => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-auth-refresh-"));

    primaryServer = http.createServer((req, res) => {
      if (req.url === "/v1/models" && req.method === "GET") {
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ object: "list", data: [] }));
        return;
      }
      if (req.url === "/v1/chat/completions" && req.method === "POST") {
        let raw = "";
        req.on("data", (c) => { raw += c; });
        req.on("end", () => {
          const body = JSON.parse(raw || "{}");
          pendingPrimaryResponses.push(res);
          if (primaryMode === "fast_502") {
            res.writeHead(502, { "Content-Type": "application/json" });
            res.end(JSON.stringify({ error: "primary 502" }));
            return;
          }
          if (primaryMode === "stall_for_hedge") {
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write(": keep-alive\n\n");
            return;
          }
          if (body.stream) {
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write('data: {"choices":[{"delta":{"content":"主路流式成稿"}}]}\n\n');
            res.write('data: {"choices":[],"usage":{"prompt_tokens":100,"completion_tokens":20,"total_tokens":120}}\n\n');
            res.end("data: [DONE]\n\n");
          } else {
            res.writeHead(200, { "Content-Type": "application/json" });
            res.end(JSON.stringify({
              id: "cmpl-primary",
              choices: [{ message: { content: "非流式成稿" } }],
              usage: { prompt_tokens: 80, completion_tokens: 20, total_tokens: 100 },
            }));
          }
        });
        return;
      }
      res.writeHead(404);
      res.end();
    });

    backupServer = http.createServer((req, res) => {
      if (req.url === "/v1/models" && req.method === "GET") {
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ object: "list", data: [] }));
        return;
      }
      if (req.url === "/v1/chat/completions" && req.method === "POST") {
        let raw = "";
        req.on("data", (c) => { raw += c; });
        req.on("end", () => {
          if (backupMode === "fast_sse") {
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write('data: {"choices":[{"delta":{"content":"备路对冲胜出"}}]}\n\n');
            res.write('data: {"choices":[],"usage":{"prompt_tokens":90,"completion_tokens":25,"total_tokens":115}}\n\n');
            res.end("data: [DONE]\n\n");
            return;
          }
          res.writeHead(502, { "Content-Type": "application/json" });
          res.end(JSON.stringify({ error: "backup 502" }));
        });
        return;
      }
      res.writeHead(404);
      res.end();
    });

    await Promise.all([
      new Promise((r) => primaryServer.listen(0, "127.0.0.1", r)),
      new Promise((r) => backupServer.listen(0, "127.0.0.1", r)),
    ]);

    const pPort = primaryServer.address().port;
    const bPort = backupServer.address().port;

    gw = await createApp(path.join(tmpDir, "gateway.sqlite"), {
      volcSpeechApiKey: "mock-volc-key",
      deepseekApiKey: "mock-primary-key",
      deepseekBaseUrl: `http://127.0.0.1:${pPort}/v1`,
      llmHedgeBaseUrl: `http://127.0.0.1:${bPort}/v1`,
      llmHedgeApiKey: "mock-backup-key",
      llmHedgeModel: "qwen-flash",
      llmHedgeDelayMs: 50,
    });
    await new Promise((r) => gw.server.listen(0, "127.0.0.1", r));
    const gwPort = gw.server.address().port;
    baseUrl = `http://127.0.0.1:${gwPort}`;
    wsBaseUrl = `ws://127.0.0.1:${gwPort}`;
  });

  after(async () => {
    for (const r of pendingPrimaryResponses) {
      try { if (!r.writableEnded) r.end(); } catch {}
    }
    gw?.server.closeAllConnections?.();
    primaryServer?.closeAllConnections?.();
    backupServer?.closeAllConnections?.();
    await Promise.all([
      new Promise((r) => (gw?.server ? gw.server.close(() => r()) : r())),
      new Promise((r) => (primaryServer ? primaryServer.close(() => r()) : r())),
      new Promise((r) => (backupServer ? backupServer.close(() => r()) : r())),
    ]);
    gw?.db.flushSync();
    if (tmpDir) fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  function createUser(tag) {
    const { user } = gw.db.upsertUserAndMaybeGrantTrial({
      id: `u-auth-${tag}`,
      email: `${tag}@example.com`,
      deviceId: `dev-auth-${tag}`,
      platform: "macos",
      ip: `198.51.100.${(tag.length * 17) % 200 + 20}`,
    });
    return user;
  }

  it("issues 90-day JWTs by default and clamps TYPEZERO_JWT_TTL_SEC & TYPEZERO_JWT_REFRESH_REMAINING_SEC", async () => {
    assert.equal(typeof resolveJwtTtlSec, "function");
    assert.equal(typeof resolveJwtRefreshRemainingSec, "function");

    // Default TTL is 90 days, clamped to [3600, 365 * 86400]
    assert.equal(resolveJwtTtlSec(undefined), 90 * 86400);
    assert.equal(resolveJwtTtlSec(""), 90 * 86400);
    assert.equal(resolveJwtTtlSec("not-a-number"), 90 * 86400);
    assert.equal(resolveJwtTtlSec(120), 3600);
    assert.equal(resolveJwtTtlSec(0), 3600);
    assert.equal(resolveJwtTtlSec(1000 * 86400), 365 * 86400);
    assert.equal(resolveJwtTtlSec(45 * 86400), 45 * 86400);

    // Default refresh threshold is 60 days, clamped cleanly below TTL
    assert.equal(resolveJwtRefreshRemainingSec(undefined, 90 * 86400), 60 * 86400);
    assert.equal(resolveJwtRefreshRemainingSec(-50, 90 * 86400), 0);
    assert.equal(resolveJwtRefreshRemainingSec(120 * 86400, 90 * 86400) < 90 * 86400, true);
    assert.equal(resolveJwtRefreshRemainingSec(30 * 86400, 90 * 86400), 30 * 86400);

    // Default signJwt uses 90 days
    const tok = signJwt({ uid: "u-ttl-check", email: "ttl@example.com" });
    const claims = decodeJwtPayload(tok);
    assert.equal(claims.exp - claims.iat, 90 * 86400);

    // Email OTP login issues 90-day JWT
    const email = "otp90d@example.com";
    const code = "123456";
    gw.db.exec(
      "INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
      [email, gw.hashOtp(email, code), "198.51.100.201", Date.now() + 600_000, Date.now()],
    );
    const verifyRes = await fetch(`${baseUrl}/api/auth/email/verify`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email, code, deviceId: "dev-otp90d", platform: "macos" }),
    });
    assert.equal(verifyRes.status, 200);
    const verifyJson = await verifyRes.json();
    const loginClaims = decodeJwtPayload(verifyJson.token);
    assert.equal(loginClaims.exp - loginClaims.iat, 90 * 86400);

    // Env override respected by createApp
    const prevTtl = process.env.TYPEZERO_JWT_TTL_SEC;
    const prevRef = process.env.TYPEZERO_JWT_REFRESH_REMAINING_SEC;
    process.env.TYPEZERO_JWT_TTL_SEC = String(14 * 86400);
    process.env.TYPEZERO_JWT_REFRESH_REMAINING_SEC = String(7 * 86400);
    let envGw;
    try {
      envGw = await createApp(path.join(tmpDir, "env-override.sqlite"), {
        volcSpeechApiKey: "mock-volc-key",
        deepseekApiKey: "mock-primary-key",
      });
      await new Promise((r) => envGw.server.listen(0, "127.0.0.1", r));
      const envBase = `http://127.0.0.1:${envGw.server.address().port}`;
      const { user } = envGw.db.upsertUserAndMaybeGrantTrial({
        id: "u-env-override",
        email: "env@example.com",
        deviceId: "dev-env",
        platform: "macos",
        ip: "198.51.100.202",
      });
      const nearExpiryTok = envGw.signJwt({ uid: user.id, email: user.email }, 5 * 86400);
      const r = await fetch(`${envBase}/api/me`, {
        headers: { Authorization: `Bearer ${nearExpiryTok}` },
      });
      assert.equal(r.status, 200);
      const refreshed = r.headers.get("x-typezero-refreshed-token");
      assert.ok(refreshed, "expected sliding refresh under custom 7d threshold");
      const refreshedClaims = decodeJwtPayload(refreshed);
      assert.equal(refreshedClaims.exp - refreshedClaims.iat, 14 * 86400);
    } finally {
      if (prevTtl === undefined) delete process.env.TYPEZERO_JWT_TTL_SEC;
      else process.env.TYPEZERO_JWT_TTL_SEC = prevTtl;
      if (prevRef === undefined) delete process.env.TYPEZERO_JWT_REFRESH_REMAINING_SEC;
      else process.env.TYPEZERO_JWT_REFRESH_REMAINING_SEC = prevRef;
      if (envGw?.server) {
        envGw.server.closeAllConnections?.();
        await new Promise((r) => envGw.server.close(() => r()));
      }
    }
  });

  it("transparently upgrades active legacy 30-day tokens to 90 days on /api/me & /api/llm/v1/models, and skips fresh 90-day tokens", async () => {
    const user = createUser("sliding");

    // 1) Legacy 30-day token (< 60 days remaining) triggers immediate sliding refresh
    const legacy30d = gw.signJwt({ uid: user.id, email: user.email }, 30 * 86400);
    const meRes1 = await fetch(`${baseUrl}/api/me`, {
      headers: { Authorization: `Bearer ${legacy30d}` },
    });
    assert.equal(meRes1.status, 200);
    const refreshed = meRes1.headers.get("x-typezero-refreshed-token");
    assert.ok(refreshed, "legacy 30d token must receive X-TypeZero-Refreshed-Token");
    assert.notEqual(refreshed, legacy30d);
    const exposeHeader = String(meRes1.headers.get("access-control-expose-headers") || "");
    assert.ok(
      exposeHeader.toLowerCase().includes("x-typezero-refreshed-token"),
      `expected Access-Control-Expose-Headers to include X-TypeZero-Refreshed-Token, got "${exposeHeader}"`,
    );
    const refreshedClaims = verifyJwt(refreshed);
    assert.equal(refreshedClaims?.uid, user.id);
    assert.equal(refreshedClaims?.email, user.email);
    assert.equal(refreshedClaims.exp - refreshedClaims.iat, 90 * 86400);

    // 2) Reusing the fresh 90-day token does NOT re-issue a token in the first 30 days
    const meRes2 = await fetch(`${baseUrl}/api/me`, {
      headers: { Authorization: `Bearer ${refreshed}` },
    });
    assert.equal(meRes2.status, 200);
    assert.equal(meRes2.headers.get("x-typezero-refreshed-token"), null);

    // 3) Token at 59 days remaining triggers refresh on /api/llm/v1/models too
    const remaining59d = gw.signJwt({ uid: user.id, email: user.email }, 59 * 86400);
    const modelsRes = await fetch(`${baseUrl}/api/llm/v1/models`, {
      headers: { Authorization: `Bearer ${remaining59d}` },
    });
    assert.equal(modelsRes.status, 200);
    const modelsRefreshed = modelsRes.headers.get("x-typezero-refreshed-token");
    assert.ok(modelsRefreshed);
    const modelsClaims = verifyJwt(modelsRefreshed);
    assert.equal(modelsClaims.exp - modelsClaims.iat, 90 * 86400);
  });

  it("preserves X-TypeZero-Refreshed-Token on SSE streaming for both primary win and cross-provider hedge win without ERR_HTTP_HEADERS_SENT", async () => {
    const user = createUser("sse-hedge");
    const legacyToken = gw.signJwt({ uid: user.id, email: user.email }, 25 * 86400);

    // Case 1: Primary fast SSE win
    primaryMode = "fast_sse";
    backupMode = "fast_sse";
    const rPrimary = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${legacyToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        stream: true,
        messages: [{ role: "user", content: "<raw_speech>主路滑动续期测试</raw_speech>" }],
      }),
    });
    assert.equal(rPrimary.status, 200);
    assert.ok(String(rPrimary.headers.get("content-type") || "").includes("text/event-stream"));
    const primaryRefreshed = rPrimary.headers.get("x-typezero-refreshed-token");
    assert.ok(primaryRefreshed, "primary SSE response must carry X-TypeZero-Refreshed-Token");
    assert.equal(verifyJwt(primaryRefreshed)?.uid, user.id);
    const primaryBody = await rPrimary.text();
    assert.ok(primaryBody.includes("主路流式成稿"));

    // Case 2: Primary stalls -> cross-provider hedge wins
    primaryMode = "stall_for_hedge";
    backupMode = "fast_sse";
    const rHedge = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${legacyToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        stream: true,
        messages: [{ role: "user", content: "<raw_speech>跨上游对冲续期测试</raw_speech>" }],
      }),
    });
    assert.equal(rHedge.status, 200);
    assert.ok(String(rHedge.headers.get("content-type") || "").includes("text/event-stream"));
    const hedgeRefreshed = rHedge.headers.get("x-typezero-refreshed-token");
    assert.ok(hedgeRefreshed, "cross-provider hedge SSE response must carry X-TypeZero-Refreshed-Token");
    assert.equal(verifyJwt(hedgeRefreshed)?.uid, user.id);
    const hedgeBody = await rHedge.text();
    assert.ok(hedgeBody.includes("备路对冲胜出"));

    // Case 3: Primary fast 502 failover -> cross-provider hedge wins
    primaryMode = "fast_502";
    backupMode = "fast_sse";
    const rFailover = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${legacyToken}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        stream: true,
        messages: [{ role: "user", content: "<raw_speech>快速故障切换续期测试</raw_speech>" }],
      }),
    });
    assert.equal(rFailover.status, 200);
    const failoverRefreshed = rFailover.headers.get("x-typezero-refreshed-token");
    assert.ok(failoverRefreshed, "fast failover SSE response must carry X-TypeZero-Refreshed-Token");
    const failoverBody = await rFailover.text();
    assert.ok(failoverBody.includes("备路对冲胜出"));

    primaryMode = "fast_sse";
  });

  it("supports explicit POST /api/auth/refresh returning { ok, token, expiresAt } + X-TypeZero-Refreshed-Token header", async () => {
    const user = createUser("explicit-refresh");
    // Even with a fresh 90-day token, explicit /api/auth/refresh must return a new token + expiresAt + header
    const freshToken = gw.signJwt({ uid: user.id, email: user.email }, 90 * 86400);
    const res1 = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: "POST",
      headers: { Authorization: `Bearer ${freshToken}` },
    });
    assert.equal(res1.status, 200);
    const headerTok1 = res1.headers.get("x-typezero-refreshed-token");
    const body1 = await res1.json();
    assert.equal(body1.ok, true);
    assert.equal(typeof body1.token, "string");
    assert.equal(headerTok1, body1.token);
    const claims1 = verifyJwt(body1.token);
    assert.equal(claims1?.uid, user.id);
    assert.equal(claims1.exp - claims1.iat, 90 * 86400);
    assert.equal(Date.parse(body1.expiresAt), claims1.exp * 1000);

    // Legacy 30-day token also upgrades cleanly via /api/auth/refresh
    const legacyToken = gw.signJwt({ uid: user.id, email: user.email }, 10 * 86400);
    const res2 = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: "POST",
      headers: { Authorization: `Bearer ${legacyToken}` },
    });
    assert.equal(res2.status, 200);
    const headerTok2 = res2.headers.get("x-typezero-refreshed-token");
    const body2 = await res2.json();
    assert.equal(body2.ok, true);
    assert.equal(headerTok2, body2.token);
    const claims2 = verifyJwt(body2.token);
    assert.equal(claims2.exp - claims2.iat, 90 * 86400);
    assert.equal(Date.parse(body2.expiresAt), claims2.exp * 1000);

    // Returned token is immediately usable
    const meRes = await fetch(`${baseUrl}/api/me`, {
      headers: { Authorization: `Bearer ${body2.token}` },
    });
    assert.equal(meRes.status, 200);
  });

  it("distinguishes auth_expired vs auth_invalid in verifyJwtDetailed and HTTP 401 while blocking banned/nonexistent/forged/expired refresh", async () => {
    assert.equal(typeof verifyJwtDetailed, "function");
    const user = createUser("security");
    const expiredToken = gw.signJwt({ uid: user.id, email: user.email }, -120);
    const tamperedExpiredToken = `${expiredToken.slice(0, -4)}AAAA`;
    const malformedToken = "not-a-valid-jwt";
    const ghostToken = gw.signJwt({ uid: "nonexistent-user-id", email: "ghost@example.com" }, 10 * 86400);

    // 1) verifyJwt preserves legacy null return; verifyJwtDetailed distinguishes expired vs invalid
    assert.equal(verifyJwt(expiredToken), null);
    assert.deepEqual(verifyJwtDetailed(expiredToken), { ok: false, reason: "expired", claims: null });
    assert.equal(verifyJwt(tamperedExpiredToken), null);
    assert.deepEqual(verifyJwtDetailed(tamperedExpiredToken), { ok: false, reason: "invalid", claims: null });
    assert.equal(verifyJwt(malformedToken), null);
    assert.deepEqual(verifyJwtDetailed(malformedToken), { ok: false, reason: "invalid", claims: null });
    assert.deepEqual(verifyJwtDetailed(""), { ok: false, reason: "invalid", claims: null });

    // 2) Expired token on /api/me & /api/auth/refresh -> 401 with code: "auth_expired", legacy Chinese error, NO refresh header
    for (const [method, endpoint] of [["GET", "/api/me"], ["POST", "/api/auth/refresh"]]) {
      const r = await fetch(`${baseUrl}${endpoint}`, {
        method,
        headers: { Authorization: `Bearer ${expiredToken}` },
      });
      assert.equal(r.status, 401);
      assert.equal(r.headers.get("x-typezero-refreshed-token"), null);
      const j = await r.json();
      assert.equal(j.code, "auth_expired");
      assert.ok(typeof j.error === "string" && j.error.includes("登录凭证"));
      assert.equal(j.token, undefined);
    }

    // 3) Tampered / malformed / missing token -> 401 with code: "auth_invalid", NO refresh header
    for (const badAuth of ["", `Bearer ${malformedToken}`, `Bearer ${tamperedExpiredToken}`]) {
      const r = await fetch(`${baseUrl}/api/me`, {
        headers: badAuth ? { Authorization: badAuth } : {},
      });
      assert.equal(r.status, 401);
      assert.equal(r.headers.get("x-typezero-refreshed-token"), null);
      const j = await r.json();
      assert.equal(j.code, "auth_invalid");
      assert.ok(typeof j.error === "string" && j.error.length > 0);
    }

    // 4) Nonexistent user -> 401 with code: "auth_invalid", NO refresh header
    const rGhost = await fetch(`${baseUrl}/api/auth/refresh`, {
      method: "POST",
      headers: { Authorization: `Bearer ${ghostToken}` },
    });
    assert.equal(rGhost.status, 401);
    assert.equal(rGhost.headers.get("x-typezero-refreshed-token"), null);
    const jGhost = await rGhost.json();
    assert.equal(jGhost.code, "auth_invalid");
    assert.equal(jGhost.error, "账号不存在");

    // 5) Banned user with valid legacy 30d token -> 403, NO refresh header on /api/me or /api/auth/refresh
    const bannedUser = createUser("banned");
    gw.db.exec("UPDATE users SET is_banned = 1 WHERE id = ?", [bannedUser.id]);
    const bannedToken = gw.signJwt({ uid: bannedUser.id, email: bannedUser.email }, 10 * 86400);
    for (const [method, endpoint] of [["GET", "/api/me"], ["POST", "/api/auth/refresh"]]) {
      const r = await fetch(`${baseUrl}${endpoint}`, {
        method,
        headers: { Authorization: `Bearer ${bannedToken}` },
      });
      assert.equal(r.status, 403);
      assert.equal(r.headers.get("x-typezero-refreshed-token"), null);
      const j = await r.json();
      assert.equal(j.token, undefined);
    }
  });

  it("emits X-TypeZero-Auth-Error header on WebSocket /api/asr/ws 401 upgrade rejections and never logs JWT plaintext", async () => {
    const user = createUser("ws-auth");
    const expiredToken = gw.signJwt({ uid: user.id, email: user.email }, -60);
    const invalidToken = `${expiredToken.slice(0, -4)}ZZZZ`;
    const ghostToken = gw.signJwt({ uid: "missing-ws-user", email: "missing@example.com" }, 10 * 86400);
    const legacyToken = gw.signJwt({ uid: user.id, email: user.email }, 15 * 86400);

    const capturedLogs = [];
    const origLog = console.log;
    const origWarn = console.warn;
    const origError = console.error;
    console.log = (...args) => { capturedLogs.push(args.join(" ")); };
    console.warn = (...args) => { capturedLogs.push(args.join(" ")); };
    console.error = (...args) => { capturedLogs.push(args.join(" ")); };

    try {
      const expRes = await connectWsExpectReject(`${wsBaseUrl}/api/asr/ws`, {
        Authorization: `Bearer ${expiredToken}`,
      });
      assert.equal(expRes.statusCode, 401);
      assert.equal(expRes.headers["x-typezero-auth-error"], "auth_expired");

      const invRes = await connectWsExpectReject(`${wsBaseUrl}/api/asr/ws`, {
        Authorization: `Bearer ${invalidToken}`,
      });
      assert.equal(invRes.statusCode, 401);
      assert.equal(invRes.headers["x-typezero-auth-error"], "auth_invalid");

      const missingRes = await connectWsExpectReject(`${wsBaseUrl}/api/asr/ws`);
      assert.equal(missingRes.statusCode, 401);
      assert.equal(missingRes.headers["x-typezero-auth-error"], "auth_invalid");

      const ghostRes = await connectWsExpectReject(`${wsBaseUrl}/api/asr/ws`, {
        Authorization: `Bearer ${ghostToken}`,
      });
      assert.equal(ghostRes.statusCode, 401);
      assert.equal(ghostRes.headers["x-typezero-auth-error"], "auth_invalid");

      const badVoucherRes = await connectWsExpectReject(`${wsBaseUrl}/api/asr/ws`, {
        Authorization: "Bearer TZ-NOPE-0000",
      });
      assert.equal(badVoucherRes.statusCode, 401);
      assert.equal(badVoucherRes.headers["x-typezero-auth-error"], "auth_invalid");

      // Also exercise sliding refresh + SSE logging to verify zero JWT leakage in logs
      const rRefresh = await fetch(`${baseUrl}/api/auth/refresh`, {
        method: "POST",
        headers: { Authorization: `Bearer ${legacyToken}` },
      });
      assert.equal(rRefresh.status, 200);
      const { token: freshTok } = await rRefresh.json();

      const rSse = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${legacyToken}`, "Content-Type": "application/json" },
        body: JSON.stringify({
          stream: true,
          messages: [{ role: "user", content: "<raw_speech>日志脱敏检查</raw_speech>" }],
        }),
      });
      assert.equal(rSse.status, 200);
      const sseRefreshed = rSse.headers.get("x-typezero-refreshed-token");
      await rSse.text();

      const allLogs = capturedLogs.join("\n");
      for (const secretTok of [expiredToken, invalidToken, ghostToken, legacyToken, freshTok, sseRefreshed]) {
        assert.ok(secretTok && secretTok.length > 20);
        assert.equal(allLogs.includes(secretTok), false, "Server logs must never contain raw JWT tokens");
      }
    } finally {
      console.log = origLog;
      console.warn = origWarn;
      console.error = origError;
    }
  });
});
