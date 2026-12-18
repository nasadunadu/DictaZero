"use strict";

const { describe, it, before, after } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const os = require("node:os");
const path = require("node:path");

process.env.ADMIN_TOKEN = "hedge-test-admin-token";
process.env.JWT_SECRET = "hedge-test-jwt-secret";

const { createApp } = require("../server");

describe("TypeZero Cloud U2 — SSE Content-Token Hedge, KeepAlive Pool & /models Warmup", () => {
  let tmpDir;
  let upstreamServer;
  let gw;
  let baseUrl;
  let upstreamUrl;
  let syntheticNow = 10_000_000;
  let scenario = "fast_ok";
  let reqSeq = 0;
  let modelsHits = 0;
  let chatHits = 0;
  let abortedLegs = [];
  let pendingUpstreamResponses = [];
  let lastMetric = null;

  before(async () => {
    tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-cloud-hedge-"));
    upstreamServer = http.createServer((req, res) => {
      if (req.url === "/v1/models" && req.method === "GET") {
        modelsHits += 1;
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ object: "list", data: [] }));
        return;
      }
      if (req.url === "/v1/chat/completions" && req.method === "POST") {
        let raw = "";
        req.on("data", (c) => { raw += c; });
        req.on("end", () => {
          const idx = ++reqSeq;
          chatHits += 1;
          pendingUpstreamResponses.push(res);
          req.on("close", () => {
            if (!res.writableEnded) abortedLegs.push(idx);
          });

          if (scenario === "fast_ok") {
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write('data: {"choices":[{"delta":{"content":"快速直达"}}]}\n\n');
            res.write('data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":200,"total_tokens":1200}}\n\n');
            res.end("data: [DONE]\n\n");
            return;
          }
          if (scenario === "fast_502") {
            res.writeHead(502, { "Content-Type": "application/json" });
            res.end(JSON.stringify({ error: "fast fail" }));
            return;
          }
          if (scenario === "hedge_wins") {
            if (idx === 1) {
              // Primary returns 200 OK + keep-alive + role + empty content, then stalls!
              res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
              res.write(": keep-alive\n\n");
              res.write('data: {"choices":[{"delta":{"role":"assistant"}}]}\n\n');
              res.write('data: {"choices":[{"delta":{"content":""}}]}\n\n');
              return;
            }
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write('data: {"choices":[{"delta":{"role":"assistant"}}]}\n\n');
            res.write('data: {"choices":[{"delta":{"content":"对冲胜出"}}]}\n\n');
            res.write('data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":200,"total_tokens":1200}}\n\n');
            res.end("data: [DONE]\n\n");
            return;
          }
          if (scenario === "primary_wins_after_hedge") {
            if (idx === 1) {
              res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
              res.write(": keep-alive\n\n");
              setTimeout(() => {
                if (!res.destroyed && !res.writableEnded) {
                  res.write('data: {"choices":[{"delta":{"content":"主路胜出"}}]}\n\n');
                  res.write('data: {"choices":[],"usage":{"prompt_tokens":1000,"completion_tokens":200,"total_tokens":1200}}\n\n');
                  res.end("data: [DONE]\n\n");
                }
              }, 115);
              return;
            }
            // Hedge stalls past primary recovery
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write(": keep-alive\n\n");
            return;
          }
          if (scenario === "primary_502_after_hedge") {
            if (idx === 1) {
              res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
              res.write(": keep-alive\n\n");
              setTimeout(() => {
                if (!res.destroyed && !res.writableEnded) res.end();
              }, 100);
              return;
            }
            setTimeout(() => {
              if (!res.destroyed && !res.writableEnded) {
                res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
                res.write('data: {"choices":[{"delta":{"content":"备路兜底"}}]}\n\n');
                res.end("data: [DONE]\n\n");
              }
            }, 60);
            return;
          }
          if (scenario === "both_stall_for_abort") {
            res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
            res.write(": keep-alive\n\n");
            return;
          }
          if (scenario === "both_502_after_hedge") {
            if (idx === 1) {
              res.writeHead(200, { "Content-Type": "text/event-stream; charset=utf-8" });
              res.write(": keep-alive\n\n");
              setTimeout(() => { if (!res.destroyed && !res.writableEnded) res.end(); }, 105);
              return;
            }
            res.writeHead(502, { "Content-Type": "application/json" });
            res.end(JSON.stringify({ error: "hedge 502" }));
          }
        });
        return;
      }
      res.writeHead(404);
      res.end();
    });

    await new Promise((r) => upstreamServer.listen(0, "127.0.0.1", r));
    upstreamUrl = `http://127.0.0.1:${upstreamServer.address().port}/v1`;
    gw = await createApp(path.join(tmpDir, "hedge.sqlite"), {
      volcSpeechApiKey: "mock-volc",
      deepseekApiKey: "mock-ds",
      deepseekBaseUrl: upstreamUrl,
      llmHedgeDelayMs: 70,
      nowFn: () => syntheticNow,
      onLlmStreamMetric: (m) => { lastMetric = m; },
    });
    await new Promise((r) => gw.server.listen(0, "127.0.0.1", r));
    baseUrl = `http://127.0.0.1:${gw.server.address().port}`;
  });

  after(async () => {
    for (const r of pendingUpstreamResponses) {
      try { if (!r.writableEnded) r.end(); } catch {}
    }
    gw?.server.closeAllConnections?.();
    upstreamServer?.closeAllConnections?.();
    await Promise.all([
      new Promise((r) => (gw?.server ? gw.server.close(() => r()) : r())),
      new Promise((r) => (upstreamServer ? upstreamServer.close(() => r()) : r())),
    ]);
    gw?.db.flushSync();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  function makeUser(tag) {
    const { user } = gw.db.upsertUserAndMaybeGrantTrial({
      id: `u-hedge-${tag}`,
      email: `${tag}@gmail.com`,
      deviceId: `dev-hedge-${tag}`,
      platform: "macos",
      ip: `198.51.100.${(tag.length * 13) % 200 + 10}`,
    });
    return { user, token: gw.signJwt({ uid: user.id, email: user.email }) };
  }

  function resetCounters(nextScenario) {
    scenario = nextScenario;
    reqSeq = 0;
    chatHits = 0;
    abortedLegs = [];
    lastMetric = null;
  }

  it("streams fast <750ms single leg with hedged=0 and single usage charge", async () => {
    const { user, token } = makeUser("fast");
    resetCounters("fast_ok");
    const r = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>快速单路</raw_speech>" }] }),
    });
    assert.equal(r.status, 200);
    const body = await r.text();
    assert.ok(body.includes("快速直达"));
    assert.equal(chatHits, 1);
    assert.equal(lastMetric?.hedged, 0);
    assert.ok((lastMetric?.upHdrMs ?? -1) >= 0 && (lastMetric?.upFirstTokMs ?? -1) >= 0);
    const logs = gw.db.queryAll("SELECT cost_micro_cny FROM usage_logs WHERE user_id = ?", [user.id]);
    assert.equal(logs.length, 1);
    assert.equal(Number(logs[0].cost_micro_cny), 75);
  });

  it("ignores keep-alive & role-only frames, triggers hedge, bills winner once, and aborts slow primary", async () => {
    const { user, token } = makeUser("hedgewins");
    resetCounters("hedge_wins");
    const r = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>对冲胜出测试</raw_speech>" }] }),
    });
    assert.equal(r.status, 200);
    const body = await r.text();
    assert.ok(body.includes("对冲胜出"));
    assert.ok(!body.includes(": keep-alive"));
    assert.equal(chatHits, 2);
    assert.equal(lastMetric?.hedged, 1);
    await new Promise((res) => setTimeout(res, 25));
    assert.ok(abortedLegs.includes(1), "Slow primary leg must be aborted when hedge wins");
    const logs = gw.db.queryAll("SELECT cost_micro_cny FROM usage_logs WHERE user_id = ?", [user.id]);
    assert.equal(logs.length, 1, "Winner must be billed strictly once");
    assert.equal(Number(logs[0].cost_micro_cny), 75);
  });

  it("lets primary win after hedge launched, aborts hedge, and bills primary strictly once", async () => {
    const { user, token } = makeUser("primarywins");
    resetCounters("primary_wins_after_hedge");
    const r = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>主路反超测试</raw_speech>" }] }),
    });
    assert.equal(r.status, 200);
    const body = await r.text();
    assert.ok(body.includes("主路胜出"));
    assert.equal(chatHits, 2);
    assert.equal(lastMetric?.hedged, 1);
    await new Promise((res) => setTimeout(res, 25));
    assert.ok(abortedLegs.includes(2), "Losing hedge leg must be aborted when primary wins");
    const logs = gw.db.queryAll("SELECT cost_micro_cny FROM usage_logs WHERE user_id = ?", [user.id]);
    assert.equal(logs.length, 1);
  });

  it("cancels hedge timer on fast primary 502 and recovers via hedge when primary drops after hedge launch", async () => {
    const { token } = makeUser("errrecover");
    resetCounters("fast_502");
    const r502 = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>快速502测试</raw_speech>" }] }),
    });
    assert.equal(r502.status, 502);
    await new Promise((res) => setTimeout(res, 95));
    assert.equal(chatHits, 1, "Fast 502 must cancel hedge timer without spawning 2nd request");

    resetCounters("primary_502_after_hedge");
    const rRecover = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>主路后断备路兜底</raw_speech>" }] }),
    });
    assert.equal(rRecover.status, 200);
    assert.ok((await rRecover.text()).includes("备路兜底"));

    resetCounters("both_502_after_hedge");
    const rBothFail = await fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>双路均败</raw_speech>" }] }),
    });
    assert.equal(rBothFail.status, 502);
  });

  it("aborts both legs and releases concurrency slot without billing when client disconnects mid-race", async () => {
    const { user, token } = makeUser("abort");
    resetCounters("both_stall_for_abort");
    const ac = new AbortController();
    setTimeout(() => ac.abort(), 110);
    await assert.rejects(() =>
      fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>竞速中断连</raw_speech>" }] }),
        signal: ac.signal,
      }),
    );
    await new Promise((res) => setTimeout(res, 30));
    assert.ok(abortedLegs.includes(1) && abortedLegs.includes(2), "Client disconnect must abort both legs");
    const logs = gw.db.queryAll("SELECT COUNT(*) AS cnt FROM usage_logs WHERE user_id = ?", [user.id]);
    assert.equal(Number(logs[0].cnt), 0);

    // Concurrency slots must be completely released (2 parallel requests succeed without 429)
    resetCounters("fast_ok");
    const [r1, r2] = await Promise.all([
      fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>槽位释放验证一</raw_speech>" }] }),
      }),
      fetch(`${baseUrl}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>槽位释放验证二</raw_speech>" }] }),
      }),
    ]);
    assert.equal(r1.status, 200);
    assert.equal(r2.status, 200);
  });

  it("throttles upstream GET /models prewarm to once per 20_000ms", async () => {
    const { token } = makeUser("modelswarm");
    modelsHits = 0;
    syntheticNow = 50_000_000;

    const r1 = await fetch(`${baseUrl}/api/llm/v1/models`, { headers: { Authorization: `Bearer ${token}` } });
    assert.equal(r1.status, 200);
    await new Promise((res) => setTimeout(res, 30));
    assert.equal(modelsHits, 1);

    syntheticNow += 10_000; // < 20_000ms
    const r2 = await fetch(`${baseUrl}/api/llm/v1/models`, { headers: { Authorization: `Bearer ${token}` } });
    assert.equal(r2.status, 200);
    await new Promise((res) => setTimeout(res, 30));
    assert.equal(modelsHits, 1, "Must throttle /models upstream prewarm inside 20s window");

    syntheticNow += 15_000; // >= 20_000ms since first
    const r3 = await fetch(`${baseUrl}/api/llm/v1/models`, { headers: { Authorization: `Bearer ${token}` } });
    assert.equal(r3.status, 200);
    await new Promise((res) => setTimeout(res, 30));
    assert.equal(modelsHits, 2, "Must prewarm again once 20s window elapsed");
  });

  it("disables hedging when llmHedgeDelayMs <= 0 and preserves winning role chunk in SSE output", async () => {
    const tmpOff = fs.mkdtempSync(path.join(os.tmpdir(), "tz-cloud-hedge-off-"));
    const gwOff = await createApp(path.join(tmpOff, "off.sqlite"), {
      volcSpeechApiKey: "mock-volc",
      deepseekApiKey: "mock-ds",
      deepseekBaseUrl: upstreamUrl,
      llmHedgeDelayMs: 0,
    });
    await new Promise((r) => gwOff.server.listen(0, "127.0.0.1", r));
    const offBase = `http://127.0.0.1:${gwOff.server.address().port}`;
    try {
      const { user } = gwOff.db.upsertUserAndMaybeGrantTrial({
        id: "u-hedge-off",
        email: "hedgeoff@gmail.com",
        deviceId: "dev-hedge-off",
        platform: "macos",
        ip: "198.51.100.220",
      });
      const tok = gwOff.signJwt({ uid: user.id, email: user.email });
      resetCounters("primary_wins_after_hedge");
      const r = await fetch(`${offBase}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${tok}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>关闭对冲验证</raw_speech>" }] }),
      });
      assert.equal(r.status, 200);
      const body = await r.text();
      assert.ok(body.includes("主路胜出"));
      assert.equal(chatHits, 1, "llmHedgeDelayMs=0 must never spawn hedge request");
    } finally {
      gwOff.server.closeAllConnections?.();
      await new Promise((r) => gwOff.server.close(() => r()));
      gwOff.db.flushSync();
      fs.rmSync(tmpOff, { recursive: true, force: true });
    }
  });

  it("falls back to built-in fetch without dispatcher when undici is unavailable and pairs undici.fetch with undici.Agent when present", async () => {
    const Module = require("node:module");
    const serverPath = require.resolve("../server");
    const originalLoad = Module._load;
    const originalCached = require.cache[serverPath];
    let fallbackServerMod;
    try {
      delete require.cache[serverPath];
      Module._load = function patchedLoad(request, parent, isMain) {
        if (request === "undici") {
          const err = new Error("Cannot find module 'undici'");
          err.code = "MODULE_NOT_FOUND";
          throw err;
        }
        return originalLoad.apply(this, arguments);
      };
      fallbackServerMod = require("../server");
    } finally {
      Module._load = originalLoad;
      if (originalCached) require.cache[serverPath] = originalCached;
      else delete require.cache[serverPath];
    }

    const tmpFb = fs.mkdtempSync(path.join(os.tmpdir(), "tz-cloud-no-undici-"));
    const gwFb = await fallbackServerMod.createApp(path.join(tmpFb, "fb.sqlite"), {
      volcSpeechApiKey: "mock-volc",
      deepseekApiKey: "mock-ds",
      deepseekBaseUrl: upstreamUrl,
      llmHedgeDelayMs: 0,
    });
    await new Promise((r) => gwFb.server.listen(0, "127.0.0.1", r));
    const fbBase = `http://127.0.0.1:${gwFb.server.address().port}`;

    const origFetch = globalThis.fetch;
    let sawExternalDispatcherOnFallback = false;
    globalThis.fetch = (url, init = {}) => {
      if (String(url).startsWith(upstreamUrl) && init && "dispatcher" in init && init.dispatcher !== undefined) {
        sawExternalDispatcherOnFallback = true;
      }
      return origFetch(url, init);
    };

    const tmpPaired = fs.mkdtempSync(path.join(os.tmpdir(), "tz-cloud-paired-undici-"));
    let pairedAgentUsed = false;
    class StubAgent { constructor(opts) { this.opts = opts; } }
    const gwPaired = await createApp(path.join(tmpPaired, "paired.sqlite"), {
      volcSpeechApiKey: "mock-volc",
      deepseekApiKey: "mock-ds",
      deepseekBaseUrl: upstreamUrl,
      llmHedgeDelayMs: 0,
      undiciImpl: {
        Agent: StubAgent,
        fetch: (url, init = {}) => {
          if (init?.dispatcher instanceof StubAgent) pairedAgentUsed = true;
          const cleanInit = { ...init };
          delete cleanInit.dispatcher;
          return origFetch(url, cleanInit);
        },
      },
    });
    await new Promise((r) => gwPaired.server.listen(0, "127.0.0.1", r));
    const pairedBase = `http://127.0.0.1:${gwPaired.server.address().port}`;

    try {
      const { user } = gwFb.db.upsertUserAndMaybeGrantTrial({
        id: "u-no-undici",
        email: "noundici@gmail.com",
        deviceId: "dev-no-undici",
        platform: "macos",
        ip: "198.51.100.221",
      });
      const tokFb = gwFb.signJwt({ uid: user.id, email: user.email });
      resetCounters("fast_ok");
      const rFb = await origFetch(`${fbBase}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${tokFb}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>无undici降级验证</raw_speech>" }] }),
      });
      assert.equal(rFb.status, 200);
      assert.ok((await rFb.text()).includes("快速直达"));
      assert.equal(sawExternalDispatcherOnFallback, false, "globalThis.fetch fallback must not receive external dispatcher");

      const { user: u2 } = gwPaired.db.upsertUserAndMaybeGrantTrial({
        id: "u-paired-undici",
        email: "pairedundici@gmail.com",
        deviceId: "dev-paired-undici",
        platform: "macos",
        ip: "198.51.100.222",
      });
      const tokPaired = gwPaired.signJwt({ uid: u2.id, email: u2.email });
      const rPaired = await origFetch(`${pairedBase}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${tokPaired}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>同源undici配对验证</raw_speech>" }] }),
      });
      assert.equal(rPaired.status, 200);
      assert.ok((await rPaired.text()).includes("快速直达"));
      assert.equal(pairedAgentUsed, true, "undici.fetch must receive Agent from same undici module");
    } finally {
      globalThis.fetch = origFetch;
      gwFb.server.closeAllConnections?.();
      gwPaired.server.closeAllConnections?.();
      await Promise.all([
        new Promise((r) => gwFb.server.close(() => r())),
        new Promise((r) => gwPaired.server.close(() => r())),
      ]);
      gwFb.db.flushSync();
      gwPaired.db.flushSync();
      fs.rmSync(tmpFb, { recursive: true, force: true });
      fs.rmSync(tmpPaired, { recursive: true, force: true });
    }
  });

  it("never triggers unhandledRejection or leaks concurrency slots when onLlmStreamMetric or db.deductUsage throws", async () => {
    const tmpErr = fs.mkdtempSync(path.join(os.tmpdir(), "tz-cloud-finally-err-"));
    const rejections = [];
    const onUnhandled = (err) => rejections.push(err);
    process.on("unhandledRejection", onUnhandled);
    const gwErr = await createApp(path.join(tmpErr, "err.sqlite"), {
      volcSpeechApiKey: "mock-volc",
      deepseekApiKey: "mock-ds",
      deepseekBaseUrl: upstreamUrl,
      llmHedgeDelayMs: 0,
      onLlmStreamMetric: () => { throw new Error("metric sink boom"); },
    });
    await new Promise((r) => gwErr.server.listen(0, "127.0.0.1", r));
    const errBase = `http://127.0.0.1:${gwErr.server.address().port}`;
    const origDeduct = gwErr.db.deductUsage.bind(gwErr.db);
    try {
      const { user } = gwErr.db.upsertUserAndMaybeGrantTrial({
        id: "u-finally-err",
        email: "finallyerr@gmail.com",
        deviceId: "dev-finally-err",
        platform: "macos",
        ip: "198.51.100.223",
      });
      const tok = gwErr.signJwt({ uid: user.id, email: user.email });
      resetCounters("fast_ok");

      const rMetricErr = await fetch(`${errBase}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${tok}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>指标回调异常</raw_speech>" }] }),
      });
      assert.equal(rMetricErr.status, 200);
      assert.ok((await rMetricErr.text()).includes("快速直达"));

      gwErr.db.deductUsage = () => { throw new Error("deduct boom"); };
      const rDeductErr = await fetch(`${errBase}/api/llm/v1/chat/completions`, {
        method: "POST",
        headers: { Authorization: `Bearer ${tok}`, "Content-Type": "application/json" },
        body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>扣费异常兜底</raw_speech>" }] }),
      });
      assert.equal(rDeductErr.status, 200);
      assert.ok((await rDeductErr.text()).includes("快速直达"));

      gwErr.db.deductUsage = origDeduct;
      const [rP1, rP2] = await Promise.all([
        fetch(`${errBase}/api/llm/v1/chat/completions`, {
          method: "POST",
          headers: { Authorization: `Bearer ${tok}`, "Content-Type": "application/json" },
          body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>并发归零验证一</raw_speech>" }] }),
        }),
        fetch(`${errBase}/api/llm/v1/chat/completions`, {
          method: "POST",
          headers: { Authorization: `Bearer ${tok}`, "Content-Type": "application/json" },
          body: JSON.stringify({ stream: true, messages: [{ role: "user", content: "<raw_speech>并发归零验证二</raw_speech>" }] }),
        }),
      ]);
      assert.equal(rP1.status, 200);
      assert.equal(rP2.status, 200);
      await new Promise((r) => setTimeout(r, 25));
      assert.equal(rejections.length, 0, "Must never emit unhandledRejection");
    } finally {
      process.off("unhandledRejection", onUnhandled);
      gwErr.db.deductUsage = origDeduct;
      gwErr.server.closeAllConnections?.();
      await new Promise((r) => gwErr.server.close(() => r()));
      gwErr.db.flushSync();
      fs.rmSync(tmpErr, { recursive: true, force: true });
    }
  });
});
