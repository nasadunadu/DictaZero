"use strict";

const { describe, it, before, after } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");
const { WebSocketServer, WebSocket } = require("ws");

process.env.ADMIN_TOKEN = "test-admin-secret-token";
process.env.JWT_SECRET = "test-jwt-secret-key-for-unit-tests";

const { createApp, MICRO_PER_CNY } = require("../server");

function waitWsOpen(ws) {
  return new Promise((resolve, reject) => {
    ws.once("open", resolve);
    ws.once("unexpected-response", (_req, res) => {
      res.resume();
      reject(new Error(`HTTP_${res.statusCode}`));
    });
    ws.once("error", reject);
  });
}

describe("TypeZero Cloud Gateway — Binary ASR WebSocket, SSE Relay & Concurrency Stress", () => {
  let tmpDir;
  let upstreamHttpServer;
  let upstreamWss;
  let upstreamMode = "ok";
  let gateway;
  let baseUrl;
  let wsBaseUrl;

  before(async () => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-cloud-nodetest-"));

    // 1. Local Mock Upstream (DeepSeek SSE HTTP + Volcengine Seed-ASR Binary WS)
    upstreamHttpServer = http.createServer((req, res) => {
      if (req.url === "/v1/chat/completions" && req.method === "POST") {
        let raw = "";
        req.on("data", (c) => { raw += c; });
        req.on("end", () => {
          if (upstreamMode === "502") {
            res.writeHead(502, { "Content-Type": "application/json" });
            res.end(JSON.stringify({ error: "upstream bad gateway" }));
            return;
          }
          if (upstreamMode === "slow_sse") {
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write('data: {"choices":[{"delta":{"content":"首段已发出内容"}}]}\n\n');
            setTimeout(() => {
              if (!res.destroyed) res.end("data: [DONE]\n\n");
            }, 300);
            return;
          }
          const body = JSON.parse(raw || "{}");
          if (body.stream) {
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write('data: {"choices":[{"delta":{"content":"流式成稿"}}]}\n\n');
            res.write('data: {"choices":[{"delta":{"content":"验证通过。"}}],"usage":{"total_tokens":180}}\n\n');
            res.end("data: [DONE]\n\n");
          } else {
            res.writeHead(200, { "Content-Type": "application/json" });
            res.end(JSON.stringify({
              id: "cmpl-1",
              choices: [{ message: { content: "非流式成稿验证通过。" } }],
              usage: { prompt_tokens: 100, completion_tokens: 20, total_tokens: 120 },
            }));
          }
        });
        return;
      }
      res.writeHead(404);
      res.end();
    });

    upstreamWss = new WebSocketServer({ server: upstreamHttpServer, path: "/sauc" });
    upstreamWss.on("connection", (ws) => {
      if (upstreamMode === "ws_error") {
        ws.close(1011, "Simulated upstream crash");
        return;
      }
      ws.on("message", (data, isBinary) => {
        // Echo binary acoustic frame back as simulated Seed-ASR server ack
        if (ws.readyState === WebSocket.OPEN) {
          ws.send(Buffer.concat([Buffer.from("ACK:"), Buffer.from(data)]), { binary: isBinary });
        }
      });
    });

    await new Promise((r) => upstreamHttpServer.listen(0, "127.0.0.1", r));
    const upPort = upstreamHttpServer.address().port;

    // 2. Start TypeZero Cloud Gateway wired to local mock upstreams
    gateway = await createApp(path.join(tmpDir, "gateway.sqlite"), {
      volcSpeechApiKey: "mock-volc-key",
      deepseekApiKey: "sk-test-mock-deepseek",
      deepseekBaseUrl: `http://127.0.0.1:${upPort}/v1`,
      upstreamAsrWsUrl: `ws://127.0.0.1:${upPort}/sauc`,
    });
    await new Promise((r) => gateway.server.listen(0, "127.0.0.1", r));
    const gwPort = gateway.server.address().port;
    baseUrl = `http://127.0.0.1:${gwPort}`;
    wsBaseUrl = `ws://127.0.0.1:${gwPort}`;
  });

  after(async () => {
    for (const c of upstreamWss?.clients || []) c.terminate();
    upstreamWss?.close();
    gateway?.server.closeAllConnections?.();
    upstreamHttpServer?.closeAllConnections?.();
    await Promise.all([
      new Promise((r) => (gateway?.server ? gateway.server.close(() => r()) : r())),
      new Promise((r) => (upstreamHttpServer ? upstreamHttpServer.close(() => r()) : r())),
    ]);
    gateway?.db.flushSync();
    if (tmpDir) {
      fs.rmSync(tmpDir, { recursive: true, force: true });
    }
  });

  let userIpSeq = 10;
  async function registerTrialUser(email, deviceId) {
    userIpSeq += 1;
    const ip = `203.0.113.${userIpSeq}`;
    const code = "888666";
    gateway.db.exec(
      "INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
      [email, gateway.hashOtp(email, code), ip, Date.now() + 600_000, Date.now()],
    );
    const res = await fetch(`${baseUrl}/api/auth/email/verify`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Forwarded-For": ip },
      body: JSON.stringify({ email, code, deviceId, platform: "macos" }),
    });
    assert.equal(res.status, 200);
    return res.json();
  }

  it("rejects unauthorized, invalid voucher, and revoked voucher WebSocket upgrades", async () => {
    const badJwtWs = new WebSocket(`${wsBaseUrl}/api/asr/ws`, {
      headers: { Authorization: "Bearer invalid.jwt.token" },
    });
    await assert.rejects(() => waitWsOpen(badJwtWs), /HTTP_401/);

    const missingVoucherWs = new WebSocket(`${wsBaseUrl}/api/asr/ws`, {
      headers: { Authorization: "Bearer TZ-ZZZZ-9999" },
    });
    await assert.rejects(() => waitWsOpen(missingVoucherWs), /HTTP_401/);

    // Create & revoke a voucher -> must return 403
    const [created] = gateway.db.createVouchers({ count: 1, quotaMinutes: 10, note: "revoked-test" });
    gateway.db.updateVoucher(created.code, { status: "revoked" });
    const disabledWs = new WebSocket(`${wsBaseUrl}/api/asr/ws`, {
      headers: { Authorization: `Bearer ${created.code}` },
    });
    await assert.rejects(() => waitWsOpen(disabledWs), /HTTP_403/);
  });

  it("streams binary Seed-ASR frames end-to-end and exempts quick <=2-frame voucher handshake probes from billing", async () => {
    const [voucher] = gateway.db.createVouchers({ count: 1, quotaMinutes: 100, note: "probe-check" });

    // 1. Quick 2-frame probe (<0.8s) -> 0 seconds billed, 0 sessions counted!
    const probeWs = new WebSocket(`${wsBaseUrl}/api/asr/ws`, {
      headers: { Authorization: `Bearer ${voucher.code}` },
    });
    await waitWsOpen(probeWs);

    const echoPromise = new Promise((resolve) => {
      probeWs.once("message", (data) => resolve(Buffer.from(data).toString("utf8")));
    });
    probeWs.send(Buffer.from("INIT_FRAME"), { binary: true });
    const ack = await echoPromise;
    assert.equal(ack, "ACK:INIT_FRAME");

    const closeDone = new Promise((r) => probeWs.once("close", r));
    probeWs.close();
    await closeDone;
    await new Promise((r) => setTimeout(r, 40));

    const afterProbe = gateway.db.findVoucherByCode(voucher.code);
    assert.equal(Number(afterProbe.used_seconds), 0);
    assert.equal(Number(afterProbe.session_count), 0);

    // 2. Real 4-frame speech session -> bills usage & increments session_count
    const realWs = new WebSocket(`${wsBaseUrl}/api/asr/ws`, {
      headers: { Authorization: `Bearer ${voucher.code}` },
    });
    await waitWsOpen(realWs);
    for (let i = 0; i < 4; i++) {
      realWs.send(Buffer.from(`PCM_CHUNK_${i}`), { binary: true });
    }
    await new Promise((r) => setTimeout(r, 50));
    const realClosed = new Promise((r) => realWs.once("close", r));
    realWs.close();
    await realClosed;
    await new Promise((r) => setTimeout(r, 40));

    const afterSpeech = gateway.db.findVoucherByCode(voucher.code);
    assert.ok(Number(afterSpeech.used_seconds) >= 0.5);
    assert.equal(Number(afterSpeech.session_count), 1);
  });

  it("enforces max 2 concurrent /api/asr/ws streams per user (429 on 3rd+) and releases slots cleanly on disconnect", async () => {
    const u = await registerTrialUser("ws-conc@gmail.com", "dev-ws-conc-1");
    const ws1 = new WebSocket(`${wsBaseUrl}/api/asr/ws`, { headers: { Authorization: `Bearer ${u.token}` } });
    const ws2 = new WebSocket(`${wsBaseUrl}/api/asr/ws`, { headers: { Authorization: `Bearer ${u.token}` } });
    await Promise.all([waitWsOpen(ws1), waitWsOpen(ws2)]);

    // 3rd, 4th, 5th concurrent streams MUST be rejected with HTTP 429
    const overflowAttempts = [1, 2, 3].map(() => {
      const w = new WebSocket(`${wsBaseUrl}/api/asr/ws`, { headers: { Authorization: `Bearer ${u.token}` } });
      return waitWsOpen(w);
    });
    const results = await Promise.allSettled(overflowAttempts);
    for (const r of results) {
      assert.equal(r.status, "rejected");
      assert.match(String(r.reason?.message), /HTTP_429/);
    }

    // Close ws1 & ws2 -> concurrency map must return to 0 so a new session succeeds
    const c1 = new Promise((r) => ws1.once("close", r));
    const c2 = new Promise((r) => ws2.once("close", r));
    ws1.close();
    ws2.close();
    await Promise.all([c1, c2]);
    await new Promise((r) => setTimeout(r, 40));

    const wsRecovered = new WebSocket(`${wsBaseUrl}/api/asr/ws`, { headers: { Authorization: `Bearer ${u.token}` } });
    await waitWsOpen(wsRecovered);
    const recClosed = new Promise((r) => wsRecovered.once("close", r));
    wsRecovered.close();
    await recClosed;
  });

  it("grants 20s one-shot recentAsrFinishGrace so final sentence LLM SSE polish succeeds even if ASR just hit 0 balance", async () => {
    const u = await registerTrialUser("grace-finish@gmail.com", "dev-grace-1");
    // Drain user balance to tiny 5 micro-CNY so this ASR session exhausts remaining balance to 0
    gateway.db.exec("UPDATE users SET balance_micro_cny = 5 WHERE id = ?", [u.user.id]);

    const ws = new WebSocket(`${wsBaseUrl}/api/asr/ws`, { headers: { Authorization: `Bearer ${u.token}` } });
    await waitWsOpen(ws);
    ws.send(Buffer.from("FINAL_UTTERANCE"), { binary: true });
    const closed = new Promise((r) => ws.once("close", r));
    ws.close();
    await closed;
    await new Promise((r) => setTimeout(r, 40));

    // User balance is now 0, yet the immediate trailing SSE polish MUST succeed once via recentAsrFinishGrace!
    upstreamMode = "ok";
    const firstPolish = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${u.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: "typezero-engine",
        stream: true,
        messages: [{ role: "user", content: "<raw_speech>最后一句收尾润色不断流</raw_speech>" }],
      }),
    });
    assert.equal(firstPolish.status, 200);
    assert.equal(firstPolish.headers.get("x-typezero-trial-status"), "exhausted");
    const sseText = await firstPolish.text();
    assert.ok(sseText.includes("流式成稿"));
    assert.ok(sseText.includes("[DONE]"));

    // Next LLM request immediately after grace consumption MUST return 402 TRIAL_EXHAUSTED
    const secondPolish = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${u.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: "typezero-engine",
        stream: false,
        messages: [{ role: "user", content: "<raw_speech>第二次请求应拦截</raw_speech>" }],
      }),
    });
    assert.equal(secondPolish.status, 402);
    const errJson = await secondPolish.json();
    assert.equal(errJson.error.code, "TRIAL_EXHAUSTED");
  });

  it("handles upstream HTTP 502, oversized payload scope (400), and critical-balance 8x concurrent race safely", async () => {
    const u = await registerTrialUser("stress-llm@gmail.com", "dev-stress-llm-1");

    // 1. Oversized >14,000 char prompt rejected with 400 INVALID_SCOPE
    const hugeRes = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${u.token}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        model: "typezero-engine",
        messages: [{ role: "user", content: `<raw_speech>${"字".repeat(14_500)}</raw_speech>` }],
      }),
    });
    assert.equal(hugeRes.status, 400);

    // 2. Upstream 502 returns desensitized UPSTREAM_ERROR without leaking internal URL/Key
    upstreamMode = "502";
    const err502 = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${u.token}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        model: "typezero-engine",
        stream: false,
        messages: [{ role: "user", content: "<raw_speech>测试上游502容错</raw_speech>" }],
      }),
    });
    assert.equal(err502.status, 502);
    const body502 = await err502.json();
    assert.equal(body502.error.code, "UPSTREAM_ERROR");
    upstreamMode = "ok";

    // 3. Critical balance (30 micro-CNY = 1 request) under 8 concurrent requests -> clean 200/429/402, balance >= 0
    gateway.db.exec("UPDATE users SET balance_micro_cny = ? WHERE id = ?", [30, u.user.id]);
    const burst = await Promise.all(
      Array.from({ length: 8 }, (_, idx) =>
        fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
          method: "POST",
          headers: { Authorization: `Bearer ${u.token}`, "Content-Type": "application/json" },
          body: JSON.stringify({
            model: "typezero-engine",
            stream: false,
            messages: [{ role: "user", content: `<raw_speech>并发压测请求 ${idx}</raw_speech>` }],
          }),
        }),
      ),
    );
    const codes = burst.map((r) => r.status);
    assert.ok(codes.every((c) => [200, 402, 429].includes(c)));
    const finalRow = gateway.db.findUserById(u.user.id);
    assert.ok(Number(finalRow.balance_micro_cny) >= 0, "Balance must never go negative under concurrent burst");
    assert.ok(MICRO_PER_CNY === 100_000);

    // 4. Client early-abort mid-SSE stream still bills already-streamed tokens (anti-free-token-abort)
    const abortUser = await registerTrialUser("sse-abort@gmail.com", "dev-sse-abort-1");
    const balBefore = Number(gateway.db.findUserById(abortUser.user.id).balance_micro_cny);
    upstreamMode = "slow_sse";
    const ac = new AbortController();
    const sseResp = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${abortUser.token}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        model: "typezero-engine",
        stream: true,
        messages: [{ role: "user", content: "<raw_speech>读完首包故意断开连接</raw_speech>" }],
      }),
      signal: ac.signal,
    });
    const streamReader = sseResp.body.getReader();
    const firstChunk = await streamReader.read();
    assert.ok(!firstChunk.done);
    ac.abort();
    await new Promise((r) => setTimeout(r, 30));
    upstreamMode = "ok";
    const balAfter = Number(gateway.db.findUserById(abortUser.user.id).balance_micro_cny);
    assert.ok(balAfter < balBefore, "Aborted mid-SSE stream must still bill streamed tokens");
  });
});
