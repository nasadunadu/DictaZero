const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

process.env.ADMIN_TOKEN = "diag-test-admin-secret";
process.env.JWT_SECRET = "diag-test-jwt-secret";

const { createApp } = require("../server");

test("Ultra-Sanitized Diagnostic Telemetry Ingest, Whitelist Stripping & Admin Query", async (t) => {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-diag-cloud-"));
  const dbPath = path.join(tmpDir, "cloud.sqlite");
  const { server, db } = await createApp(dbPath, {
    volcSpeechApiKey: "mock-volc-key",
    deepseekApiKey: "mock-ds-key",
  });

  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address();
  const base = `http://127.0.0.1:${port}`;
  const adminHeaders = {
    "x-admin-token": "diag-test-admin-secret",
    "Content-Type": "application/json",
  };

  t.after(async () => {
    await new Promise((resolve) => server.close(resolve));
    fs.rmSync(tmpDir, { recursive: true, force: true });
  });

  // Seed a known user bound to dev-tristan-01 so device lookup enriches email automatically
  db.upsertUserAndMaybeGrantTrial({
    id: "u-diag-1",
    email: "tristan@example.com",
    deviceId: "dev-tristan-01",
    platform: "macos",
    ip: "127.0.0.1",
  });

  await t.test("POST /api/telemetry/diagnostics strips CJK/free-text & tags BLEED_SUSPECT + STALE_CTX + GUARD_HIT", async () => {
    const res = await fetch(`${base}/api/telemetry/diagnostics`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        deviceId: "dev-tristan-01",
        events: [
          {
            ts: Date.now(),
            appVer: "0.7.3",
            appBuild: "51",
            osVer: "15.3.1",
            arch: "arm64",
            mode: "dictate",
            asr: "volc",
            llmProvider: "deepseek",
            model: "deepseek-flash",
            style: "structured",
            hasCustomStyle: true,
            liveInline: true,
            warmStandby: false,
            appBundle: "com.tencent.xinWeChat 绝密聊天窗口标题",
            gapSec: 320,
            sameApp: true,
            dialogCtxChars: 100,
            recentCtxChars: 110,
            asrRawChars: 2,
            draftChars: 2,
            emittedChars: 2,
            boxLen: 2,
            finalChars: 38,
            durationMs: 450,
            asrMs: 210,
            ttftMs: 180,
            llmTotalMs: 290,
            e2eMs: 520,
            fastPath: false,
            specStatus: "skip-fastbypass",
            guardHit: "shortOverExpand",
            finalizeBranch: "cmdACopyPaste_exactFull",
            landed: true,
            errorCode: "",
            leakedFreeTextField: "不应该被存储的任何正文内容",
          },
          {
            ts: Date.now(),
            appVer: "0.7.3",
            mode: "dictate",
            asr: "volc",
            appBundle: "com.tencent.xinWeChat",
            gapSec: 400,
            sameApp: true,
            dialogCtxChars: 0,
            recentCtxChars: 0,
            asrRawChars: 2,
            finalChars: 2,
            e2eMs: 190,
            fastPath: true,
            guardHit: "none",
            finalizeBranch: "exactMatch",
            landed: true,
          },
        ],
      }),
    });
    assert.equal(res.status, 200);
    const data = await res.json();
    assert.equal(data.ok, true);
    assert.equal(data.accepted, 2);
  });

  await t.test("GET /api/admin/diagnostics requires admin auth and filters by email & anomalyOnly", async () => {
    const unauth = await fetch(`${base}/api/admin/diagnostics`);
    assert.equal(unauth.status, 401);

    const allRes = await fetch(`${base}/api/admin/diagnostics?q=tristan`, { headers: adminHeaders });
    assert.equal(allRes.status, 200);
    const allData = await allRes.json();
    assert.equal(allData.total, 2);
    assert.equal(allData.anomalyCount, 1);

    const anomRes = await fetch(`${base}/api/admin/diagnostics?q=tristan&anomalyOnly=1`, { headers: adminHeaders });
    assert.equal(anomRes.status, 200);
    const anomData = await anomRes.json();
    assert.equal(anomData.events.length, 1);
    const ev = anomData.events[0];
    assert.equal(ev.user_email, "tristan@example.com");
    assert.equal(ev.app_bundle, "com.tencent.xinWeChat");
    assert.ok(ev.anomaly_flags.includes("BLEED_SUSPECT"));
    assert.ok(ev.anomaly_flags.includes("STALE_CTX"));
    assert.ok(ev.anomaly_flags.includes("GUARD_HIT"));
    // Verify no CJK text survived into stored JSON
    const serialized = JSON.stringify(ev);
    assert.equal(/[\u4e00-\u9fff]/.test(serialized), false);
  });

  await t.test("pruneExpiredRecords deletes diagnostic_events older than 14 days", () => {
    const oldIso = new Date(Date.now() - 20 * 86400 * 1000).toISOString();
    db.exec("UPDATE diagnostic_events SET received_at = ? WHERE id = 1", [oldIso]);
    db.pruneExpiredRecords();
    const after = db.queryDiagnosticEvents({ limit: 50 });
    assert.equal(after.total, 1);
  });
});
