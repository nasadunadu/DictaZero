"use strict";

const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

process.env.ADMIN_TOKEN = "test-admin-secret-token";
process.env.JWT_SECRET = "test-jwt-secret-key-for-unit-tests";

const { createApp } = require("./server");

async function run() {
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "tz-cloud-test-"));
  const dbPath = path.join(tmpDir, "test.sqlite");
  const feishuEvents = [];
  const { server, db, hashOtp, notifyFeishuVoucherExhausted } = await createApp(dbPath, {
    onFeishuNotify: async (evt) => {
      feishuEvents.push(evt);
    },
    getVersionManifest: async () => ({
      ok: true,
      version: "0.5.6",
      tag: "v0.5.6",
      name: "DictaZero v0.5.6",
      publishedAt: "2026-11-23T06:00:00Z",
      releaseNotes: "Auto-update + Doubao vouchers",
      releaseUrl: "https://github.com/nasadunadu/DictaZero/releases/tag/v0.5.6",
      macos: { dmgUrl: "https://dictazero.mykkai.com/downloads/DictaZero-v0.5.6-macOS-arm64.dmg", sha256: "" },
      windows: { setupUrl: "https://dictazero.mykkai.com/downloads/TypeZero-v0.5.6-Windows-x64-setup.exe", sha256: "" },
    }),
  });

  await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  const { port } = server.address();
  const base = `http://127.0.0.1:${port}`;

  try {
    // 1. Health endpoint reflects ¥3.00 / 30 days / 300 min / 1500 LLM defaults
    const healthRes = await fetch(`${base}/api/health`);
    assert.equal(healthRes.status, 200);
    const health = await healthRes.json();
    assert.equal(health.ok, true);
    assert.equal(health.trialBonusCny, 3);
    assert.equal(health.trialDurationDays, 30);
    assert.equal(health.trialAsrMinutes, 300);
    assert.equal(health.trialLlmCount, 1500);

    // 2. Reject disposable email
    const dispRes = await fetch(`${base}/api/auth/email/send-code`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: "abuse@tempmail.com" }),
    });
    assert.equal(dispRes.status, 403);

    // 3. First user email OTP verify -> gets 30-day / 300min / 1500 LLM / ¥3.00 trial on device A
    const email1 = "alice@gmail.com";
    const code1 = "123456";
    db.exec(
      "INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
      [email1, hashOtp(email1, code1), "127.0.0.1", Date.now() + 600_000, Date.now()],
    );
    const v1Res = await fetch(`${base}/api/auth/email/verify`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: email1, code: code1, deviceId: "device-aaa-111", platform: "macos" }),
    });
    assert.equal(v1Res.status, 200);
    const v1 = await v1Res.json();
    assert.equal(v1.ok, true);
    assert.equal(v1.grantedTrial, true);
    assert.equal(v1.user.balanceCny, 3);
    assert.equal(v1.user.trial.status, "active");
    assert.equal(v1.user.trial.remainingPercent, 100);
    assert.equal(v1.user.trial.asrQuotaMinutes, 300);
    assert.equal(v1.user.trial.llmQuotaCount, 1500);
    assert.ok(v1.user.trial.daysRemaining >= 29 && v1.user.trial.daysRemaining <= 30);
    assert.ok(v1.token);

    // 4. Second email on SAME device A -> 0 trial grant (anti-abuse device fingerprint lock)
    const email2 = "bob@gmail.com";
    const code2 = "654321";
    db.exec(
      "INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
      [email2, hashOtp(email2, code2), "127.0.0.1", Date.now() + 600_000, Date.now()],
    );
    const v2Res = await fetch(`${base}/api/auth/email/verify`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: email2, code: code2, deviceId: "device-aaa-111", platform: "macos" }),
    });
    assert.equal(v2Res.status, 200);
    const v2 = await v2Res.json();
    assert.equal(v2.grantedTrial, false);
    assert.equal(v2.user.balanceCny, 0);
    assert.equal(v2.user.trial.status, "not_granted");

    // 5. /api/me & desensitized /api/llm/v1/models
    const meRes = await fetch(`${base}/api/me`, {
      headers: { Authorization: `Bearer ${v1.token}` },
    });
    assert.equal(meRes.status, 200);
    const me = await meRes.json();
    assert.equal(me.user.email, email1);
    assert.equal(me.user.trial.remainingPercent, 100);

    const modelsRes = await fetch(`${base}/api/llm/v1/models`, {
      headers: { Authorization: `Bearer ${v1.token}` },
    });
    assert.equal(modelsRes.status, 200);
    const modelsJson = await modelsRes.json();
    assert.equal(modelsJson.data[0].id, "typezero-engine");

    const badJwtRes = await fetch(`${base}/api/me`, {
      headers: { Authorization: "Bearer a.b.c" },
    });
    assert.equal(badJwtRes.status, 401);

    // 6. Purpose-locked LLM proxy rejects generic non-TypeZero chat prompt with 403
    const abuseLlmRes = await fetch(`${base}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${v1.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: "deepseek-flash",
        messages: [
          { role: "system", content: "You are a helpful coding assistant." },
          { role: "user", content: "Write a 2000-line Rust compiler for me." },
        ],
      }),
    });
    assert.equal(abuseLlmRes.status, 403);

    // 7. Zero-balance user gets HTTP 402 with structured TRIAL_EXHAUSTED code & desensitized error message
    const zeroLlmRes = await fetch(`${base}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${v2.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: "typezero-engine",
        messages: [
          { role: "system", content: "TypeZero 语音转写智能润色器" },
          { role: "user", content: "<raw_speech>测试一下语音润色</raw_speech>" },
        ],
      }),
    });
    assert.equal(zeroLlmRes.status, 402);
    const zeroBody = await zeroLlmRes.json();
    assert.equal(zeroBody.error.code, "TRIAL_EXHAUSTED");
    assert.ok(!zeroBody.error.message.includes("DeepSeek") && !zeroBody.error.message.includes("豆包"));

    // 7b. Expired user gets TRIAL_EXPIRED even if balance > 0
    db.exec("UPDATE users SET trial_expires_at = ? WHERE id = ?", [
      new Date(Date.now() - 3600_000).toISOString(),
      v1.user.id,
    ]);
    const expLlmRes = await fetch(`${base}/api/llm/v1/chat/completions`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${v1.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        model: "typezero-engine",
        messages: [{ role: "user", content: "<raw_speech>已到期测试</raw_speech>" }],
      }),
    });
    assert.equal(expLlmRes.status, 402);
    const expBody = await expLlmRes.json();
    assert.equal(expBody.error.code, "TRIAL_EXPIRED");
    // Restore alice expiry for subsequent tests
    db.exec("UPDATE users SET trial_expires_at = ? WHERE id = ?", [
      new Date(Date.now() + 30 * 86400_000).toISOString(),
      v1.user.id,
    ]);

    // 8. Admin API: overview, grant +¥3.00 to bob (also extends expiry & quotas), ban & unban
    const unauthAdmin = await fetch(`${base}/api/admin/overview`);
    assert.equal(unauthAdmin.status, 401);

    const overviewRes = await fetch(`${base}/api/admin/overview`, {
      headers: { "X-Admin-Token": process.env.ADMIN_TOKEN },
    });
    assert.equal(overviewRes.status, 200);
    const overview = await overviewRes.json();
    assert.equal(overview.users.length, 2);

    const grantRes = await fetch(`${base}/api/admin/users/${v2.user.id}/grant`, {
      method: "POST",
      headers: {
        "X-Admin-Token": process.env.ADMIN_TOKEN,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ amountCny: 3.0 }),
    });
    assert.equal(grantRes.status, 200);
    const granted = await grantRes.json();
    assert.equal(granted.user.balanceCny, 3);
    assert.equal(granted.user.trial.status, "active");
    assert.equal(granted.user.trial.asrQuotaMinutes, 300);
    assert.equal(granted.user.trial.llmQuotaCount, 1500);

    const banRes = await fetch(`${base}/api/admin/users/${v2.user.id}/ban`, {
      method: "POST",
      headers: {
        "X-Admin-Token": process.env.ADMIN_TOKEN,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ banned: true }),
    });
    assert.equal(banRes.status, 200);

    const bannedMe = await fetch(`${base}/api/me`, {
      headers: { Authorization: `Bearer ${v2.token}` },
    });
    assert.equal(bannedMe.status, 403);

    // 9. Admin console HTML serves cleanly
    const adminHtml = await fetch(`${base}/admin`);
    assert.equal(adminHtml.status, 200);
    const htmlText = await adminHtml.text();
    assert.ok(htmlText.includes("申请审核与发码台"));
    assert.ok(htmlText.includes("需要我处理的申请"));

    // 10. Doubao ASR Voucher lifecycle: create (500 min) -> status check -> usage deduction -> exhaustion triggers Feishu once -> top-up resets
    const createVRes = await fetch(`${base}/api/admin/vouchers`, {
      method: "POST",
      headers: {
        "X-Admin-Token": process.env.ADMIN_TOKEN,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ note: "测试朋友老王", quotaMinutes: 500, count: 1 }),
    });
    assert.equal(createVRes.status, 200);
    const createdV = await createVRes.json();
    assert.equal(createdV.vouchers.length, 1);
    const vCode = createdV.vouchers[0].code;
    assert.ok(vCode.startsWith("TZ-"));
    assert.equal(createdV.vouchers[0].quotaMinutes, 500);
    assert.equal(createdV.vouchers[0].remainingMinutes, 500);

    const statusRes = await fetch(`${base}/api/voucher/status`, {
      headers: { Authorization: `Bearer ${vCode}` },
    });
    assert.equal(statusRes.status, 200);
    const statusBody = await statusRes.json();
    assert.equal(statusBody.voucher.code, vCode);
    assert.equal(statusBody.voucher.note, "测试朋友老王");
    assert.equal(statusBody.voucher.exhausted, false);

    // Deduct 499 min -> not exhausted yet
    const u1 = db.recordVoucherUsage({ code: vCode, durationSeconds: 499 * 60, model: "volc.seedasr.sauc.duration" });
    assert.equal(u1.justExhausted, false);
    // Deduct 2 min -> hits 501/500 min -> exhausted & triggers Feishu alert once
    const u2 = db.recordVoucherUsage({ code: vCode, durationSeconds: 120, model: "volc.seedasr.sauc.duration" });
    assert.equal(u2.justExhausted, true);
    await notifyFeishuVoucherExhausted(u2.voucher);
    assert.equal(feishuEvents.length, 1);
    assert.ok(feishuEvents[0].markdown.includes(vCode));
    // Further deduction does NOT re-trigger Feishu
    const u3 = db.recordVoucherUsage({ code: vCode, durationSeconds: 10, model: "volc.seedasr.sauc.duration" });
    assert.equal(u3.justExhausted, false);

    // Admin top-up +500 minutes -> no longer exhausted & resets notified flag
    const topupRes = await fetch(`${base}/api/admin/vouchers/${encodeURIComponent(vCode)}/update`, {
      method: "POST",
      headers: {
        "X-Admin-Token": process.env.ADMIN_TOKEN,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ addMinutes: 500 }),
    });
    assert.equal(topupRes.status, 200);
    const topupBody = await topupRes.json();
    assert.equal(topupBody.voucher.quotaMinutes, 1000);
    assert.equal(topupBody.voucher.exhausted, false);
    assert.equal(topupBody.voucher.notifiedExhausted, false);

    // 11. /api/version auto-update manifest endpoint
    const verRes = await fetch(`${base}/api/version`);
    assert.equal(verRes.status, 200);
    const verBody = await verRes.json();
    assert.equal(verBody.ok, true);
    assert.equal(verBody.version, "0.5.6");
    assert.ok(verBody.macos.dmgUrl.includes("DictaZero-v0.5.6"));
    assert.ok(verBody.windows.setupUrl.includes("TypeZero-v0.5.6"));

    // 12. Progress bar consistency & budget alert dedup check
    db.deductUsage({
      userId: v1.user.id,
      email: email1,
      service: "asr",
      model: "volc.seedasr.sauc.duration",
      units: 14_400, // 240 / 300 min (80% used -> 20% left -> low)
      costMicroCny: 201_600,
    });
    const meLowRes = await fetch(`${base}/api/me`, {
      headers: { Authorization: `Bearer ${v1.token}` },
    });
      const meLow = await meLowRes.json();
    assert.equal(meLow.user.trial.status, "low");
    assert.equal(meLow.user.trial.remainingPercent, 20);
    assert.equal(meLow.user.trial.asrUsedMinutes, 240);
    assert.equal(meLow.user.trial.asrRemainingMinutes, 60);

    // 13. Removed /api/pet/analyze-photo must return 404 (photo-pet studio deprecated)
    const removedPetRes = await fetch(`${base}/api/pet/analyze-photo`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${v1.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ imageDataUrl: "not-a-data-url" }),
    });
    assert.equal(removedPetRes.status, 404);

    // 14. Official VIP Redeem Codes: guest zero-login redeem -> permanent quota -> stack 2nd code -> reject replay/revoke/legacy -> merge on email bind
    const createVipRes = await fetch(`${base}/api/admin/vip-codes`, {
      method: "POST",
      headers: {
        "X-Admin-Token": process.env.ADMIN_TOKEN,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ note: "好友测试", amountCny: 5, count: 3 }),
    });
    assert.equal(createVipRes.status, 200);
    const createdVip = await createVipRes.json();
    assert.equal(createdVip.vipCodes.length, 3);
    const [vipCode1, vipCode2, vipCode3] = createdVip.vipCodes.map((c) => c.code);
    assert.ok(vipCode1.startsWith("TZV-"));

    // Revoke code 3
    const revokeVipRes = await fetch(`${base}/api/admin/vip-codes/${encodeURIComponent(vipCode3)}/update`, {
      method: "POST",
      headers: {
        "X-Admin-Token": process.env.ADMIN_TOKEN,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ status: "revoked" }),
    });
    assert.equal(revokeVipRes.status, 200);

    // Guest redeems code 1 WITHOUT email login (¥5 ceiling, unlimited within cap, naturally carries over with no expiry)
    const guestRedeem1Res = await fetch(`${base}/api/vip/redeem`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code: vipCode1, deviceId: "guest-device-999", platform: "macos" }),
    });
    assert.equal(guestRedeem1Res.status, 200);
    const gr1 = await guestRedeem1Res.json();
    assert.equal(gr1.ok, true);
    assert.ok(gr1.token);
    assert.equal(gr1.user.isGuest, true);
    assert.equal(gr1.user.balanceCny, 5);
    assert.equal(gr1.user.trial.monthlyUnlimited, true);
    assert.equal(gr1.user.trial.asrQuotaMinutes, 0);
    assert.equal(gr1.user.trial.llmQuotaCount, 0);
    assert.equal(gr1.user.trial.daysRemaining, null); // Unused quota naturally carries over
    assert.equal(gr1.user.redemptions.length, 1);

    // Same guest stacks code 2 -> balance ¥10, still no expiry
    const guestRedeem2Res = await fetch(`${base}/api/vip/redeem`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${gr1.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ code: vipCode2, deviceId: "guest-device-999", platform: "macos" }),
    });
    assert.equal(guestRedeem2Res.status, 200);
    const gr2 = await guestRedeem2Res.json();
    assert.equal(gr2.user.balanceCny, 10);
    assert.equal(gr2.user.trial.monthlyUnlimited, true);
    assert.equal(gr2.user.trial.daysRemaining, null);
    assert.equal(gr2.user.redemptions.length, 2);

    // Replay code 1 -> 409
    const replayRes = await fetch(`${base}/api/vip/redeem`, {
      method: "POST",
      headers: { Authorization: `Bearer ${gr1.token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ code: vipCode1 }),
    });
    assert.equal(replayRes.status, 409);

    // Revoked code 3 -> 403
    const revokedRes = await fetch(`${base}/api/vip/redeem`, {
      method: "POST",
      headers: { Authorization: `Bearer ${gr1.token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ code: vipCode3 }),
    });
    assert.equal(revokedRes.status, 403);

    // Legacy Doubao TZ- voucher -> 400 with helpful message
    const legacyRes = await fetch(`${base}/api/vip/redeem`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ code: vCode }),
    });
    assert.equal(legacyRes.status, 400);

    // Guest later binds email -> balance & redemptions merge cleanly into email account, still naturally carrying over
    const bindEmail = "charlie@gmail.com";
    const bindOtp = "888999";
    db.exec(
      "INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
      [bindEmail, hashOtp(bindEmail, bindOtp), "127.0.0.1", Date.now() + 600_000, Date.now()],
    );
    const bindRes = await fetch(`${base}/api/auth/email/verify`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${gr1.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ email: bindEmail, code: bindOtp, deviceId: "guest-device-999", platform: "macos" }),
    });
    assert.equal(bindRes.status, 200);
    const bound = await bindRes.json();
    assert.equal(bound.user.isGuest, false);
    assert.equal(bound.user.email, bindEmail);
    assert.ok(bound.user.balanceCny >= 10);
    assert.equal(bound.user.trial.daysRemaining, null);
    assert.equal(bound.user.redemptions.length, 2);

    // 15. Direct Quota Application & Approval rules (Registered Users Only, Zero Email Code Flow):
    // (a) Unregistered / unauthenticated user -> 401 blocked with registration reminder
    const unregApplyRes = await fetch(`${base}/api/vip/apply`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ useCase: "写文档", occupation: "产品经理", reason: "想试用" }),
    });
    assert.equal(unregApplyRes.status, 401);

    // (a2) Missing required fields for registered user -> 400
    const badApplyRes = await fetch(`${base}/api/vip/apply`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${bound.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ useCase: "", occupation: "产品经理", reason: "想试用" }),
    });
    assert.equal(badApplyRes.status, 400);

    // (b) Newly registered user with no quota -> 200 pending application + Feishu alert + /api/me reflects pending
    const newRegEmail = "new-applicant@example.com";
    const newRegOtpCode = "246810";
    db.exec("INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, '127.0.0.1', ?, 0, ?)", [
      newRegEmail,
      hashOtp(newRegEmail, newRegOtpCode),
      Date.now() + 600_000,
      Date.now(),
    ]);
    const newRegAuth = await (await fetch(`${base}/api/auth/email/verify`, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ email: newRegEmail, code: newRegOtpCode, deviceId: "brand-new-device-101" }),
    })).json();
    db.exec("UPDATE users SET balance_micro_cny = 0, trial_granted = 0 WHERE id = ?", [newRegAuth.user.id]);

    const firstApplyRes = await fetch(`${base}/api/vip/apply`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${newRegAuth.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        useCase: "日常写文档、微信沟通和写代码",
        occupation: "产品经理",
        reason: "高频语音输入需求，想体验免配置官方引擎",
        deviceId: "brand-new-device-101",
      }),
    });
    assert.equal(firstApplyRes.status, 200);
    const firstApplied = await firstApplyRes.json();
    assert.equal(firstApplied.ok, true);
    assert.equal(firstApplied.application.status, "pending");
    assert.equal(firstApplied.application.occupation, "产品经理");
    assert.ok(feishuEvents.some((e) => String(e.title || "").includes("配额申请")));

    const mePending = await (await fetch(`${base}/api/me`, {
      headers: { Authorization: `Bearer ${newRegAuth.token}` },
    })).json();
    assert.equal(mePending.user.latestApplication.id, firstApplied.application.id);
    assert.equal(mePending.user.latestApplication.status, "pending");

    // (b2) Admin rejects with empty reason -> 400; rejects with reason -> 200 & visible on /api/me, and allows immediate re-apply!
    const badRejectRes = await fetch(`${base}/api/admin/vip-applications/${firstApplied.application.id}/reject`, {
      method: "POST",
      headers: { "X-Admin-Token": process.env.ADMIN_TOKEN, "Content-Type": "application/json" },
      body: JSON.stringify({ reason: "   " }),
    });
    assert.equal(badRejectRes.status, 400);

    const rejectRes = await fetch(`${base}/api/admin/vip-applications/${firstApplied.application.id}/reject`, {
      method: "POST",
      headers: { "X-Admin-Token": process.env.ADMIN_TOKEN, "Content-Type": "application/json" },
      body: JSON.stringify({ reason: "请补充更具体的使用场景" }),
    });
    assert.equal(rejectRes.status, 200);
    const rejected = await rejectRes.json();
    assert.equal(rejected.ok, true);
    assert.equal(rejected.application.status, "rejected");
    assert.equal(rejected.application.reviewNote, "请补充更具体的使用场景");

    const meRejected = await (await fetch(`${base}/api/me`, {
      headers: { Authorization: `Bearer ${newRegAuth.token}` },
    })).json();
    assert.equal(meRejected.user.latestApplication.status, "rejected");
    assert.equal(meRejected.user.latestApplication.reviewNote, "请补充更具体的使用场景");

    // After rejection, user can immediately re-submit without waiting 7 days
    const reapplyAfterRejectRes = await fetch(`${base}/api/vip/apply`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${newRegAuth.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        useCase: "每天会议纪要 + 代码注释 + 产品 PRD",
        occupation: "产品经理",
        reason: "已补充详细场景，恳请开通",
        deviceId: "brand-new-device-101",
      }),
    });
    assert.equal(reapplyAfterRejectRes.status, 200);

    // (c) User who STILL has remaining quota -> 429 (naturally carries over; wait until exhausted)
    const activeApplyRes = await fetch(`${base}/api/vip/apply`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${bound.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        useCase: "再领 5 块",
        occupation: "产品经理",
        reason: "还没用完但想再囤一个",
        deviceId: "guest-device-999",
      }),
    });
    assert.equal(activeApplyRes.status, 429);
    const activeApplied = await activeApplyRes.json();
    assert.ok(String(activeApplied.error || "").includes("尚有剩余"));

    // (c2) Once user reaches >= 90% usage (<= 10% remaining) -> allow early top-up re-application!
    db.exec("UPDATE users SET balance_micro_cny = 80000, total_used_micro_cny = 920000 WHERE id = ?", [bound.user.id]);
    const nearLimitApplyRes = await fetch(`${base}/api/vip/apply`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${bound.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        useCase: "高频语音输入",
        occupation: "产品经理",
        reason: "已用超 90%，提前申请补充配额避免中断",
        deviceId: "guest-device-999",
      }),
    });
    assert.equal(nearLimitApplyRes.status, 200);
    const nearLimitApplied = await nearLimitApplyRes.json();
    assert.equal(nearLimitApplied.ok, true);
    assert.equal(nearLimitApplied.kind, "topup");
    assert.ok(feishuEvents.some((e) => String(e.title || "").includes("已用超 90%")));

    // Clear pending application for exhausted test below
    db.exec("DELETE FROM vip_code_applications WHERE id = ?", [nearLimitApplied.application.id]);

    // (d) Once user hits the ¥5 ceiling (balance_micro_cny = 0, even within 30 days) -> allow top-up re-application!
    db.exec("UPDATE users SET balance_micro_cny = 0 WHERE id = ?", [bound.user.id]);
    const topupApplyRes = await fetch(`${base}/api/vip/apply`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${bound.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        useCase: "高频语音输入",
        occupation: "产品经理",
        reason: "已经用完 5 元份额，申请作者再补充配额",
        deviceId: "guest-device-999",
      }),
    });
    assert.equal(topupApplyRes.status, 200);
    const topupApplied = await topupApplyRes.json();
    assert.equal(topupApplied.ok, true);
    assert.equal(topupApplied.kind, "topup");
    assert.ok(feishuEvents.some((e) => String(e.title || "").includes("申请补充配额")));

    // (e) Duplicate top-up request while pending -> 429 debounce
    const dupTopupRes = await fetch(`${base}/api/vip/apply`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${bound.token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        useCase: "高频语音输入",
        occupation: "产品经理",
        reason: "连点两次",
        deviceId: "guest-device-999",
      }),
    });
    assert.equal(dupTopupRes.status, 429);

    // (f) Admin approves top-up application -> credits registered user directly with zero email code flow!
    const approveRes = await fetch(`${base}/api/admin/vip-applications/${topupApplied.application.id}/approve`, {
      method: "POST",
      headers: {
        "X-Admin-Token": process.env.ADMIN_TOKEN,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({ amountCny: 5 }),
    });
    assert.equal(approveRes.status, 200);
    const approved = await approveRes.json();
    assert.equal(approved.ok, true);
    assert.equal(approved.autoRedeemed, true);
    assert.equal(approved.creditedAccount, bindEmail);
    assert.equal(approved.grantedAmountCny, 5);
    assert.equal(approved.application.status, "approved");

    // Verify user's balance was restored cleanly to ¥5 (100%) & latestApplication reflects approved
    const meAfterApprove = await (await fetch(`${base}/api/me`, {
      headers: { Authorization: `Bearer ${bound.token}` },
    })).json();
    assert.equal(meAfterApprove.user.balanceCny, 5);
    assert.equal(meAfterApprove.user.trial.remainingPercent, 100);
    assert.equal(meAfterApprove.user.trial.daysRemaining, null);
    assert.equal(meAfterApprove.user.latestApplication.status, "approved");
    assert.equal(meAfterApprove.user.latestApplication.grantedAmountCny, 5);

    console.log("✅ All 15 TypeZero Cloud backend test suites passed!");
  } finally {
    server.close();
    db.flushSync();
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }
}

run().catch((err) => {
  console.error("❌ Test failed:", err);
  process.exit(1);
});
