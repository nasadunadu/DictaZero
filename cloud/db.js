"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const initSqlJs = require("sql.js");

// Currency unit: micro-CNY (100,000 micro-CNY = ¥1.00)
const MICRO_PER_CNY = 100_000;
const VOUCHER_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

class CloudDB {
  constructor(dbFilePath) {
    this.dbFilePath = dbFilePath;
    this.db = null;
    this.saveTimer = null;
  }

  async init() {
    const SQL = await initSqlJs();
    const dir = path.dirname(this.dbFilePath);
    fs.mkdirSync(dir, { recursive: true });

    if (fs.existsSync(this.dbFilePath)) {
      const buf = fs.readFileSync(this.dbFilePath);
      this.db = new SQL.Database(buf);
    } else {
      this.db = new SQL.Database();
    }

    this.db.run(`
      CREATE TABLE IF NOT EXISTS settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS users (
        id TEXT PRIMARY KEY,
        email TEXT UNIQUE NOT NULL,
        google_sub TEXT,
        platform TEXT DEFAULT '',
        device_id TEXT DEFAULT '',
        balance_micro_cny INTEGER NOT NULL DEFAULT 0,
        trial_initial_micro_cny INTEGER NOT NULL DEFAULT 0,
        total_used_micro_cny INTEGER NOT NULL DEFAULT 0,
        asr_seconds_used REAL NOT NULL DEFAULT 0,
        llm_requests_used INTEGER NOT NULL DEFAULT 0,
        trial_asr_quota_sec REAL NOT NULL DEFAULT 18000,
        trial_llm_quota_count INTEGER NOT NULL DEFAULT 1500,
        trial_expires_at TEXT,
        trial_granted INTEGER NOT NULL DEFAULT 0,
        is_banned INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        last_seen_at TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS device_claims (
        device_id TEXT PRIMARY KEY,
        user_id TEXT NOT NULL,
        claimed_at TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS ip_trial_claims (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        ip TEXT NOT NULL,
        user_id TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );

      CREATE TABLE IF NOT EXISTS email_otps (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        email TEXT NOT NULL,
        code_hash TEXT NOT NULL,
        ip TEXT NOT NULL,
        expires_at INTEGER NOT NULL,
        used INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      );

      CREATE TABLE IF NOT EXISTS usage_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id TEXT NOT NULL,
        email TEXT NOT NULL,
        service TEXT NOT NULL,
        model TEXT NOT NULL,
        units REAL NOT NULL,
        cost_micro_cny INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        day_key TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS voucher_codes (
        code TEXT PRIMARY KEY,
        note TEXT NOT NULL DEFAULT '',
        quota_seconds REAL NOT NULL DEFAULT 30000,
        used_seconds REAL NOT NULL DEFAULT 0,
        session_count INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'active',
        notified_exhausted INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL,
        activated_at TEXT,
        last_used_at TEXT
      );

      CREATE TABLE IF NOT EXISTS vip_redeem_codes (
        code TEXT PRIMARY KEY,
        note TEXT NOT NULL DEFAULT '',
        amount_micro_cny INTEGER NOT NULL DEFAULT 500000,
        duration_days INTEGER NOT NULL DEFAULT 30,
        asr_quota_sec REAL NOT NULL DEFAULT 0,
        llm_quota_count INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'active',
        redeemed_by_user_id TEXT,
        redeemed_by_email TEXT,
        redeemed_at TEXT,
        created_at TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS vip_code_applications (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id TEXT NOT NULL DEFAULT '',
        user_email TEXT NOT NULL DEFAULT '',
        contact TEXT NOT NULL DEFAULT '',
        occupation TEXT NOT NULL DEFAULT '',
        use_case TEXT NOT NULL DEFAULT '',
        reason TEXT NOT NULL DEFAULT '',
        kind TEXT NOT NULL DEFAULT 'monthly',
        issued_code TEXT NOT NULL DEFAULT '',
        status TEXT NOT NULL DEFAULT 'pending',
        review_note TEXT NOT NULL DEFAULT '',
        reviewed_at TEXT,
        granted_amount_cny REAL NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS diagnostic_events (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        received_at TEXT NOT NULL,
        event_ts INTEGER NOT NULL,
        user_id TEXT NOT NULL DEFAULT '',
        user_email TEXT NOT NULL DEFAULT '',
        device_id TEXT NOT NULL DEFAULT '',
        app_ver TEXT NOT NULL DEFAULT '',
        app_build TEXT NOT NULL DEFAULT '',
        os_ver TEXT NOT NULL DEFAULT '',
        arch TEXT NOT NULL DEFAULT '',
        mode TEXT NOT NULL DEFAULT '',
        asr TEXT NOT NULL DEFAULT '',
        llm_provider TEXT NOT NULL DEFAULT '',
        model TEXT NOT NULL DEFAULT '',
        style TEXT NOT NULL DEFAULT '',
        has_custom_style INTEGER NOT NULL DEFAULT 0,
        live_inline INTEGER NOT NULL DEFAULT 1,
        warm_standby INTEGER NOT NULL DEFAULT 0,
        app_bundle TEXT NOT NULL DEFAULT '',
        gap_sec INTEGER NOT NULL DEFAULT -1,
        same_app INTEGER NOT NULL DEFAULT 0,
        dialog_ctx_chars INTEGER NOT NULL DEFAULT 0,
        recent_ctx_chars INTEGER NOT NULL DEFAULT 0,
        preceding_chars INTEGER NOT NULL DEFAULT 0,
        selected_chars INTEGER NOT NULL DEFAULT 0,
        asr_raw_chars INTEGER NOT NULL DEFAULT 0,
        draft_chars INTEGER NOT NULL DEFAULT 0,
        emitted_chars INTEGER NOT NULL DEFAULT 0,
        box_len INTEGER NOT NULL DEFAULT -1,
        final_chars INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        asr_ms INTEGER NOT NULL DEFAULT 0,
        ttft_ms INTEGER NOT NULL DEFAULT 0,
        llm_total_ms INTEGER NOT NULL DEFAULT 0,
        e2e_ms INTEGER NOT NULL DEFAULT 0,
        fast_path INTEGER NOT NULL DEFAULT 0,
        spec_status TEXT NOT NULL DEFAULT '',
        guard_hit TEXT NOT NULL DEFAULT '',
        finalize_branch TEXT NOT NULL DEFAULT '',
        landed INTEGER NOT NULL DEFAULT 1,
        error_code TEXT NOT NULL DEFAULT '',
        anomaly_flags TEXT NOT NULL DEFAULT ''
      );

      CREATE INDEX IF NOT EXISTS idx_usage_day ON usage_logs(day_key);
      CREATE INDEX IF NOT EXISTS idx_usage_user ON usage_logs(user_id);
      CREATE INDEX IF NOT EXISTS idx_otp_email ON email_otps(email);
      CREATE INDEX IF NOT EXISTS idx_voucher_created ON voucher_codes(created_at);
      CREATE INDEX IF NOT EXISTS idx_vip_redeem_created ON vip_redeem_codes(created_at);
      CREATE INDEX IF NOT EXISTS idx_vip_redeem_user ON vip_redeem_codes(redeemed_by_user_id);
      CREATE INDEX IF NOT EXISTS idx_vip_apply_created ON vip_code_applications(created_at);
      CREATE INDEX IF NOT EXISTS idx_ip_claims_ip ON ip_trial_claims(ip, created_at);
      CREATE INDEX IF NOT EXISTS idx_diag_received ON diagnostic_events(received_at);
      CREATE INDEX IF NOT EXISTS idx_diag_email ON diagnostic_events(user_email);
      CREATE INDEX IF NOT EXISTS idx_diag_device ON diagnostic_events(device_id);
    `);

    // Safe forward migrations for existing DBs
    const migrations = [
      "ALTER TABLE voucher_codes ADD COLUMN activated_at TEXT",
      "ALTER TABLE users ADD COLUMN trial_initial_micro_cny INTEGER NOT NULL DEFAULT 0",
      "ALTER TABLE users ADD COLUMN trial_asr_quota_sec REAL NOT NULL DEFAULT 18000",
      "ALTER TABLE users ADD COLUMN trial_llm_quota_count INTEGER NOT NULL DEFAULT 1500",
      "ALTER TABLE users ADD COLUMN trial_expires_at TEXT",
      "ALTER TABLE vip_redeem_codes ADD COLUMN duration_days INTEGER NOT NULL DEFAULT 30",
      "ALTER TABLE vip_code_applications ADD COLUMN kind TEXT NOT NULL DEFAULT 'monthly'",
      "ALTER TABLE vip_code_applications ADD COLUMN issued_code TEXT NOT NULL DEFAULT ''",
      "ALTER TABLE vip_code_applications ADD COLUMN review_note TEXT NOT NULL DEFAULT ''",
      "ALTER TABLE vip_code_applications ADD COLUMN reviewed_at TEXT",
      "ALTER TABLE vip_code_applications ADD COLUMN granted_amount_cny REAL NOT NULL DEFAULT 0",
      "ALTER TABLE email_otps ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0",
    ];
    for (const sql of migrations) {
      try {
        this.db.run(sql);
      } catch (_) {
        // Column already exists
      }
    }

    const defaults = {
      trial_bonus_micro_cny: String(300_000), // ¥3.00 hard cost cap per user
      trial_duration_days: "30",
      trial_asr_quota_sec: String(300 * 60), // 300 minutes
      trial_llm_quota_count: "1500",
      daily_budget_micro_cny: String(5_000_000), // ¥50.00 / day
      total_budget_micro_cny: String(100_000_000), // ¥1000.00 total
      archived_usage_micro_cny: "0",
      trial_signup_enabled: "1",
      relay_enabled: "1",
      feishu_webhook_url: "",
      feishu_webhook_secret: "",
      budget_alert_day_80: "",
      budget_alert_day_100: "",
      budget_alert_total_80: "0",
      budget_alert_total_100: "0",
    };
    for (const [k, v] of Object.entries(defaults)) {
      this.db.run("INSERT OR IGNORE INTO settings (key, value) VALUES (?, ?)", [k, v]);
    }

    this.pruneExpiredRecords();
    this.flushSync();
    return this;
  }

  /**
   * Prunes expired ephemeral rows so sql.js export/flushSync never grows unboundedly,
   * while archiving pruned `usage_logs` spend atomically so cumulative total budget never rolls back:
   * - email_otps: older than 24h (INTEGER epoch ms)
   * - ip_trial_claims: older than 35 days (INTEGER epoch ms)
   * - usage_logs: older than 90 days (ISO-8601 UTC string; cost rolled into `archived_usage_micro_cny` first)
   */
  pruneExpiredRecords(nowMs = Date.now()) {
    if (!this.db) return { pruned: 0 };
    const otpCutoffMs = nowMs - 24 * 3600 * 1000;
    const ipCutoffMs = nowMs - 35 * 86400 * 1000;
    const usageCutoffIso = new Date(nowMs - 90 * 86400 * 1000).toISOString();
    const diagCutoffIso = new Date(nowMs - 14 * 86400 * 1000).toISOString();

    const expiredUsageRow = this.queryOne(
      "SELECT COALESCE(SUM(cost_micro_cny), 0) AS total FROM usage_logs WHERE created_at < ?",
      [usageCutoffIso],
    );
    const expiringCostMicro = Math.max(0, Math.round(Number(expiredUsageRow?.total || 0)));

    this.db.run("BEGIN TRANSACTION");
    try {
      if (expiringCostMicro > 0) {
        const prevArchived = Math.max(0, Math.round(Number(this.getSetting("archived_usage_micro_cny", "0")) || 0));
        this.db.run(
          "INSERT OR REPLACE INTO settings (key, value) VALUES ('archived_usage_micro_cny', ?)",
          [String(prevArchived + expiringCostMicro)],
        );
      }
      this.db.run("DELETE FROM email_otps WHERE created_at < ? OR expires_at < ?", [otpCutoffMs, otpCutoffMs]);
      this.db.run("DELETE FROM ip_trial_claims WHERE created_at < ?", [ipCutoffMs]);
      this.db.run("DELETE FROM usage_logs WHERE created_at < ?", [usageCutoffIso]);
      this.db.run("DELETE FROM diagnostic_events WHERE received_at < ?", [diagCutoffIso]);
      this.db.run(
        "DELETE FROM diagnostic_events WHERE id NOT IN (SELECT id FROM diagnostic_events ORDER BY id DESC LIMIT 25000)",
      );
      this.db.run("COMMIT");
    } catch (err) {
      try {
        this.db.run("ROLLBACK");
      } catch (_) {}
      throw err;
    }
    return { otpCutoffMs, ipCutoffMs, usageCutoffIso, diagCutoffIso, archivedDeltaMicroCny: expiringCostMicro };
  }

  scheduleSave() {
    if (!this.db || this.saveTimer) return;
    this.saveTimer = setTimeout(() => {
      this.saveTimer = null;
      this.flushSync({ silentMissingDir: true });
    }, 800);
    if (typeof this.saveTimer.unref === "function") this.saveTimer.unref();
  }

  flushSync({ silentMissingDir = false } = {}) {
    if (this.saveTimer) {
      clearTimeout(this.saveTimer);
      this.saveTimer = null;
    }
    if (!this.db) return;
    if (silentMissingDir && !fs.existsSync(path.dirname(this.dbFilePath))) return;
    const data = this.db.export();
    const tmp = `${this.dbFilePath}.tmp`;
    fs.writeFileSync(tmp, Buffer.from(data));
    fs.renameSync(tmp, this.dbFilePath);
  }

  close({ flush = false } = {}) {
    if (this.saveTimer) {
      clearTimeout(this.saveTimer);
      this.saveTimer = null;
    }
    if (!this.db) return;
    if (flush && fs.existsSync(path.dirname(this.dbFilePath))) {
      this.flushSync({ silentMissingDir: true });
    }
    try {
      this.db.close();
    } catch (_) {}
    this.db = null;
  }

  queryOne(sql, params = []) {
    const stmt = this.db.prepare(sql);
    try {
      stmt.bind(params);
      if (stmt.step()) {
        return stmt.getAsObject();
      }
      return null;
    } finally {
      stmt.free();
    }
  }

  queryAll(sql, params = []) {
    const stmt = this.db.prepare(sql);
    const rows = [];
    try {
      stmt.bind(params);
      while (stmt.step()) {
        rows.push(stmt.getAsObject());
      }
      return rows;
    } finally {
      stmt.free();
    }
  }

  exec(sql, params = []) {
    this.db.run(sql, params);
    this.scheduleSave();
  }

  getSetting(key, fallback = "") {
    if (!this.db) return fallback;
    const row = this.queryOne("SELECT value FROM settings WHERE key = ?", [String(key)]);
    return row && row.value !== undefined && row.value !== null ? String(row.value) : fallback;
  }

  setSetting(key, value) {
    if (!this.db) return;
    this.exec("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)", [String(key), String(value ?? "")]);
    this.flushSync();
  }

  getSettings() {
    const rows = this.queryAll("SELECT key, value FROM settings");
    const map = {};
    for (const r of rows) map[r.key] = r.value;
    return {
      trialBonusMicroCny: Number(map.trial_bonus_micro_cny || 300_000),
      trialDurationDays: Math.max(1, Number(map.trial_duration_days || 30)),
      trialAsrQuotaSec: Math.max(60, Number(map.trial_asr_quota_sec || 18_000)),
      trialLlmQuotaCount: Math.max(10, Number(map.trial_llm_quota_count || 1500)),
      dailyBudgetMicroCny: Number(map.daily_budget_micro_cny || 5_000_000),
      totalBudgetMicroCny: Number(map.total_budget_micro_cny || 100_000_000),
      trialSignupEnabled: map.trial_signup_enabled !== "0",
      relayEnabled: map.relay_enabled !== "0",
      feishuWebhookUrl: String(map.feishu_webhook_url || "").trim(),
      feishuWebhookSecret: String(map.feishu_webhook_secret || "").trim(),
      budgetAlertDay80: String(map.budget_alert_day_80 || ""),
      budgetAlertDay100: String(map.budget_alert_day_100 || ""),
      budgetAlertTotal80: map.budget_alert_total_80 === "1",
      budgetAlertTotal100: map.budget_alert_total_100 === "1",
    };
  }

  updateSettings(patch) {
    const mapping = {
      trialBonusMicroCny: "trial_bonus_micro_cny",
      trialDurationDays: "trial_duration_days",
      trialAsrQuotaSec: "trial_asr_quota_sec",
      trialLlmQuotaCount: "trial_llm_quota_count",
      dailyBudgetMicroCny: "daily_budget_micro_cny",
      totalBudgetMicroCny: "total_budget_micro_cny",
      trialSignupEnabled: "trial_signup_enabled",
      relayEnabled: "relay_enabled",
      feishuWebhookUrl: "feishu_webhook_url",
      feishuWebhookSecret: "feishu_webhook_secret",
      budgetAlertDay80: "budget_alert_day_80",
      budgetAlertDay100: "budget_alert_day_100",
      budgetAlertTotal80: "budget_alert_total_80",
      budgetAlertTotal100: "budget_alert_total_100",
    };
    for (const [k, dbKey] of Object.entries(mapping)) {
      if (patch[k] !== undefined) {
        const val = typeof patch[k] === "boolean" ? (patch[k] ? "1" : "0") : String(patch[k]);
        this.exec("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)", [dbKey, val]);
      }
    }
    this.flushSync();
    return this.getSettings();
  }

  todayKey() {
    // Asia/Shanghai day key (UTC+8)
    const now = new Date(Date.now() + 8 * 3600 * 1000);
    return now.toISOString().slice(0, 10);
  }

  getBudgetSnapshot() {
    const cfg = this.getSettings();
    const today = this.todayKey();
    const todayRow = this.queryOne(
      "SELECT COALESCE(SUM(cost_micro_cny), 0) AS total FROM usage_logs WHERE day_key = ?",
      [today],
    );
    const allRow = this.queryOne(
      "SELECT COALESCE(SUM(cost_micro_cny), 0) AS total FROM usage_logs",
    );
    const archivedSpent = Math.max(0, Math.round(Number(this.getSetting("archived_usage_micro_cny", "0")) || 0));
    const usersFloorRow = this.queryOne(
      "SELECT COALESCE(SUM(total_used_micro_cny), 0) AS total FROM users",
    );
    const todaySpent = Number(todayRow?.total || 0);
    const activeLogsSpent = Number(allRow?.total || 0);
    const usersSpentFloor = Number(usersFloorRow?.total || 0);
    const totalSpent = Math.max(archivedSpent + activeLogsSpent, usersSpentFloor);
    const withinDaily = todaySpent < cfg.dailyBudgetMicroCny;
    const withinTotal = totalSpent < cfg.totalBudgetMicroCny;

    return {
      ...cfg,
      todayKey: today,
      todaySpentMicroCny: todaySpent,
      totalSpentMicroCny: totalSpent,
      withinBudget: cfg.relayEnabled && withinDaily && withinTotal,
      remainingDailyMicroCny: Math.max(0, cfg.dailyBudgetMicroCny - todaySpent),
      remainingTotalMicroCny: Math.max(0, cfg.totalBudgetMicroCny - totalSpent),
    };
  }

  /**
   * Checks if daily/total budget crossed 80% or 100% thresholds and returns new alert descriptors (at most once per threshold).
   */
  consumePendingBudgetAlerts() {
    const b = this.getBudgetSnapshot();
    const alerts = [];
    const patch = {};

    const dayRatio = b.dailyBudgetMicroCny > 0 ? b.todaySpentMicroCny / b.dailyBudgetMicroCny : 0;
    const totalRatio = b.totalBudgetMicroCny > 0 ? b.totalSpentMicroCny / b.totalBudgetMicroCny : 0;

    if (dayRatio >= 1 && b.budgetAlertDay100 !== b.todayKey) {
      patch.budgetAlertDay100 = b.todayKey;
      patch.budgetAlertDay80 = b.todayKey;
      alerts.push({ kind: "daily_100", snapshot: b });
    } else if (dayRatio >= 0.8 && b.budgetAlertDay80 !== b.todayKey) {
      patch.budgetAlertDay80 = b.todayKey;
      alerts.push({ kind: "daily_80", snapshot: b });
    }

    if (totalRatio >= 1 && !b.budgetAlertTotal100) {
      patch.budgetAlertTotal100 = true;
      patch.budgetAlertTotal80 = true;
      alerts.push({ kind: "total_100", snapshot: b });
    } else if (totalRatio >= 0.8 && !b.budgetAlertTotal80) {
      patch.budgetAlertTotal80 = true;
      alerts.push({ kind: "total_80", snapshot: b });
    }

    if (Object.keys(patch).length > 0) {
      this.updateSettings(patch);
    }
    return alerts;
  }

  findUserByEmail(email) {
    return this.queryOne("SELECT * FROM users WHERE LOWER(email) = LOWER(?)", [email.trim()]);
  }

  findUserById(id) {
    return this.queryOne("SELECT * FROM users WHERE id = ?", [id]);
  }

  upsertUserAndMaybeGrantTrial({ id, email, googleSub = null, deviceId = "", platform = "", ip = "" }) {
    const cleanEmail = email.trim().toLowerCase();
    const nowMs = Date.now();
    const now = new Date(nowMs).toISOString();
    let user = this.findUserByEmail(cleanEmail);

    if (user) {
      this.exec(
        "UPDATE users SET last_seen_at = ?, google_sub = COALESCE(?, google_sub), platform = CASE WHEN ? != '' THEN ? ELSE platform END WHERE id = ?",
        [now, googleSub, platform, platform, user.id],
      );
      return { user: this.findUserById(user.id), isNew: false, grantedTrial: false };
    }

    const budget = this.getBudgetSnapshot();
    const cleanDevice = (deviceId || "").trim().slice(0, 128);
    const cleanIp = String(ip || "").trim().slice(0, 96);
    let canGrant = budget.trialSignupEnabled && budget.withinBudget;

    if (canGrant && cleanDevice) {
      const existingClaim = this.queryOne("SELECT device_id FROM device_claims WHERE device_id = ?", [
        cleanDevice,
      ]);
      if (existingClaim) {
        canGrant = false;
      }
    }

    // Soft IP anti-abuse guard: at most 3 distinct new-device trial grants per IP within 24h
    if (canGrant && cleanIp && cleanIp !== "unknown") {
      const since = nowMs - 24 * 3600 * 1000;
      const ipRow = this.queryOne(
        "SELECT COUNT(*) AS cnt FROM ip_trial_claims WHERE ip = ? AND created_at >= ?",
        [cleanIp, since],
      );
      if (Number(ipRow?.cnt || 0) >= 3) {
        canGrant = false;
      }
    }

    const initialBalance = canGrant ? budget.trialBonusMicroCny : 0;
    const quotaAsrSec = canGrant ? budget.trialAsrQuotaSec : 0;
    const quotaLlmCount = canGrant ? budget.trialLlmQuotaCount : 0;
    const expiresAt = canGrant
      ? new Date(nowMs + budget.trialDurationDays * 86400 * 1000).toISOString()
      : null;

    this.exec(
      `INSERT INTO users (
         id, email, google_sub, platform, device_id,
         balance_micro_cny, trial_initial_micro_cny,
         trial_asr_quota_sec, trial_llm_quota_count, trial_expires_at,
         trial_granted, created_at, last_seen_at
       )
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        id,
        cleanEmail,
        googleSub,
        platform,
        cleanDevice,
        initialBalance,
        initialBalance,
        quotaAsrSec,
        quotaLlmCount,
        expiresAt,
        canGrant ? 1 : 0,
        now,
        now,
      ],
    );

    if (canGrant && cleanDevice) {
      this.exec(
        "INSERT OR IGNORE INTO device_claims (device_id, user_id, claimed_at) VALUES (?, ?, ?)",
        [cleanDevice, id, now],
      );
    }
    if (canGrant && cleanIp && cleanIp !== "unknown") {
      this.exec(
        "INSERT INTO ip_trial_claims (ip, user_id, created_at) VALUES (?, ?, ?)",
        [cleanIp, id, nowMs],
      );
    }
    this.flushSync();
    return { user: this.findUserById(id), isNew: true, grantedTrial: canGrant };
  }

  grantUserExtra({ userId, amountCny = 0, addDays = 0, addAsrMinutes = 0, addLlmCount = 0 }) {
    const user = this.findUserById(userId);
    if (!user) return null;

    const addMicro = Math.round(Number(amountCny || 0) * MICRO_PER_CNY);
    const prevBalance = Math.max(0, Number(user.balance_micro_cny || 0));
    const nextBalance = Math.max(0, prevBalance + addMicro);
    const prevInitial = Math.max(
      Number(user.trial_initial_micro_cny || 0),
      prevBalance + Number(user.total_used_micro_cny || 0),
    );
    const isNearLimitOrEmpty = prevBalance <= 0 || (prevInitial > 0 && prevBalance <= prevInitial * 0.10);
    const nextInitial = addMicro > 0
      ? (isNearLimitOrEmpty ? nextBalance : prevInitial + addMicro)
      : prevInitial;

    const wasMonthlyUnlimited =
      Number(user.trial_asr_quota_sec || 0) === 0 &&
      Number(user.trial_llm_quota_count || 0) === 0 &&
      Number(user.trial_granted || 0) === 1;

    const derivedAsrMin = addAsrMinutes || (!wasMonthlyUnlimited && addMicro > 0 ? Math.round((addMicro / MICRO_PER_CNY) * 100) : 0);
    const derivedLlm = addLlmCount || (!wasMonthlyUnlimited && addMicro > 0 ? Math.round((addMicro / MICRO_PER_CNY) * 500) : 0);
    const derivedDays = addDays || (!wasMonthlyUnlimited && addMicro > 0 ? 30 : 0);

    const nextAsrQuotaSec = wasMonthlyUnlimited && !addAsrMinutes
      ? 0
      : Math.max(0, Number(user.trial_asr_quota_sec || 0) + derivedAsrMin * 60);
    const nextLlmQuotaCount = wasMonthlyUnlimited && !addLlmCount
      ? 0
      : Math.max(0, Number(user.trial_llm_quota_count || 0) + derivedLlm);

    let nextExpiresAt = user.trial_expires_at || null;
    if (derivedDays > 0) {
      const baseMs = Math.max(Date.now(), nextExpiresAt ? Date.parse(nextExpiresAt) || 0 : 0);
      nextExpiresAt = new Date(baseMs + derivedDays * 86400 * 1000).toISOString();
    }

    this.exec(
      `UPDATE users
       SET balance_micro_cny = ?,
           trial_initial_micro_cny = ?,
           trial_asr_quota_sec = ?,
           trial_llm_quota_count = ?,
           trial_expires_at = ?,
           trial_granted = CASE WHEN ? > 0 THEN 1 ELSE trial_granted END
       WHERE id = ?`,
      [nextBalance, nextInitial, nextAsrQuotaSec, nextLlmQuotaCount, nextExpiresAt, nextBalance, user.id],
    );
    this.flushSync();
    return this.findUserById(user.id);
  }

  deductUsage({ userId, email, service, model, units, costMicroCny }) {
    const cost = Math.max(1, Math.round(costMicroCny));
    const now = new Date().toISOString();
    const dayKey = this.todayKey();

    if (service === "asr") {
      this.exec(
        `UPDATE users
         SET balance_micro_cny = MAX(0, balance_micro_cny - ?),
             total_used_micro_cny = total_used_micro_cny + ?,
             asr_seconds_used = asr_seconds_used + ?,
             last_seen_at = ?
         WHERE id = ?`,
        [cost, cost, units, now, userId],
      );
    } else {
      this.exec(
        `UPDATE users
         SET balance_micro_cny = MAX(0, balance_micro_cny - ?),
             total_used_micro_cny = total_used_micro_cny + ?,
             llm_requests_used = llm_requests_used + 1,
             last_seen_at = ?
         WHERE id = ?`,
        [cost, cost, now, userId],
      );
    }

    this.exec(
      `INSERT INTO usage_logs (user_id, email, service, model, units, cost_micro_cny, created_at, day_key)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [userId, email, service, model, units, cost, now, dayKey],
    );
  }

  // ---------- Doubao ASR Voucher Codes ----------

  static normalizeVoucherCode(raw) {
    return String(raw || "").trim().toUpperCase();
  }

  static generateVoucherCode() {
    const pick = (n) => {
      const bytes = crypto.randomBytes(n);
      let s = "";
      for (let i = 0; i < n; i++) {
        s += VOUCHER_ALPHABET[bytes[i] % VOUCHER_ALPHABET.length];
      }
      return s;
    };
    return `TZ-${pick(4)}-${pick(4)}`;
  }

  findVoucherByCode(code) {
    const clean = CloudDB.normalizeVoucherCode(code);
    if (!clean) return null;
    return this.queryOne("SELECT * FROM voucher_codes WHERE UPPER(code) = ?", [clean]);
  }

  listVouchers(limit = 200) {
    return this.queryAll("SELECT * FROM voucher_codes ORDER BY created_at DESC LIMIT ?", [limit]);
  }

  createVouchers({ count = 1, quotaMinutes = 500, note = "" }) {
    const n = Math.min(50, Math.max(1, Math.round(Number(count) || 1)));
    const mins = Math.max(1, Number(quotaMinutes) || 500);
    const quotaSec = Math.round(mins * 60);
    const cleanNote = String(note || "").trim().slice(0, 80);
    const now = new Date().toISOString();
    const created = [];

    for (let i = 0; i < n; i++) {
      let code = CloudDB.generateVoucherCode();
      while (this.findVoucherByCode(code)) {
        code = CloudDB.generateVoucherCode();
      }
      const itemNote = n > 1 && cleanNote ? `${cleanNote} #${i + 1}` : cleanNote;
      this.exec(
        `INSERT INTO voucher_codes (code, note, quota_seconds, used_seconds, session_count, status, notified_exhausted, created_at, activated_at, last_used_at)
         VALUES (?, ?, ?, 0, 0, 'active', 0, ?, NULL, NULL)`,
        [code, itemNote, quotaSec, now],
      );
      created.push(this.findVoucherByCode(code));
    }
    this.flushSync();
    return created;
  }

  updateVoucher(code, { note, quotaMinutes, addMinutes, status } = {}) {
    const row = this.findVoucherByCode(code);
    if (!row) return null;

    let nextNote = row.note || "";
    if (note !== undefined) {
      nextNote = String(note || "").trim().slice(0, 80);
    }

    let nextQuotaSec = Number(row.quota_seconds || 0);
    if (quotaMinutes !== undefined && Number.isFinite(Number(quotaMinutes)) && Number(quotaMinutes) >= 0) {
      nextQuotaSec = Math.round(Number(quotaMinutes) * 60);
    } else if (addMinutes !== undefined && Number.isFinite(Number(addMinutes)) && Number(addMinutes) !== 0) {
      nextQuotaSec = Math.max(0, Math.round(nextQuotaSec + Number(addMinutes) * 60));
    }

    let nextStatus = row.status || "active";
    if (status === "active" || status === "revoked") {
      nextStatus = status;
    }

    const usedSec = Number(row.used_seconds || 0);
    const nextNotified = nextQuotaSec > usedSec ? 0 : Number(row.notified_exhausted || 0);

    this.exec(
      `UPDATE voucher_codes
       SET note = ?, quota_seconds = ?, status = ?, notified_exhausted = ?
       WHERE code = ?`,
      [nextNote, nextQuotaSec, nextStatus, nextNotified, row.code],
    );
    this.flushSync();
    return this.findVoucherByCode(row.code);
  }

  markVoucherActivated(code) {
    const row = this.findVoucherByCode(code);
    if (!row) return null;
    if (row.activated_at) return row;
    const now = new Date().toISOString();
    this.exec(
      `UPDATE voucher_codes SET activated_at = COALESCE(activated_at, ?) WHERE code = ?`,
      [now, row.code],
    );
    this.flushSync();
    return this.findVoucherByCode(row.code);
  }

  recordVoucherUsage({ code, durationSeconds, model, costMicroCny, countSession = true }) {
    const row = this.findVoucherByCode(code);
    if (!row) return { voucher: null, justExhausted: false };

    const dur = Math.max(0.1, Number(durationSeconds) || 0);
    const cost = Math.max(1, Math.round(costMicroCny || dur * 16));
    const now = new Date().toISOString();
    const dayKey = this.todayKey();

    const prevUsed = Number(row.used_seconds || 0);
    const quotaSec = Number(row.quota_seconds || 0);
    const nextUsed = Number((prevUsed + dur).toFixed(2));
    const wasNotified = Number(row.notified_exhausted || 0) === 1;
    const isNowExhausted = nextUsed >= quotaSec;
    const justExhausted = isNowExhausted && !wasNotified;
    const nextNotified = justExhausted || wasNotified ? 1 : 0;

    this.exec(
      `UPDATE voucher_codes
       SET used_seconds = ?,
           session_count = session_count + ?,
           notified_exhausted = ?,
           activated_at = COALESCE(activated_at, ?),
           last_used_at = ?
       WHERE code = ?`,
      [nextUsed, countSession ? 1 : 0, nextNotified, now, now, row.code],
    );

    const displayLabel = row.note ? `[兑换码] ${row.note} (${row.code})` : `[兑换码] ${row.code}`;
    this.exec(
      `INSERT INTO usage_logs (user_id, email, service, model, units, cost_micro_cny, created_at, day_key)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
      [`voucher:${row.code}`, displayLabel, "asr_voucher", model, Number(dur.toFixed(2)), cost, now, dayKey],
    );
    this.flushSync();
    return { voucher: this.findVoucherByCode(row.code), justExhausted };
  }

  // ---------- Official VIP Redeem Codes (Permanent Quota Top-Up) ----------

  static isGuestEmail(email) {
    return typeof email === "string" && email.toLowerCase().endsWith("@device.typezero.local");
  }

  static generateVipRedeemCode() {
    const pick = (n) => {
      const bytes = crypto.randomBytes(n);
      let s = "";
      for (let i = 0; i < n; i++) {
        s += VOUCHER_ALPHABET[bytes[i] % VOUCHER_ALPHABET.length];
      }
      return s;
    };
    return `TZV-${pick(4)}-${pick(4)}`;
  }

  findVipRedeemCode(code) {
    const clean = CloudDB.normalizeVoucherCode(code);
    if (!clean) return null;
    return this.queryOne("SELECT * FROM vip_redeem_codes WHERE UPPER(code) = ?", [clean]);
  }

  listVipRedeemCodes(limit = 200) {
    return this.queryAll("SELECT * FROM vip_redeem_codes ORDER BY created_at DESC LIMIT ?", [limit]);
  }

  listUserVipRedemptions(userId, limit = 20) {
    if (!userId) return [];
    return this.queryAll(
      "SELECT * FROM vip_redeem_codes WHERE redeemed_by_user_id = ? ORDER BY redeemed_at DESC LIMIT ?",
      [userId, limit],
    );
  }

  createVipRedeemCodes({ count = 1, amountCny = 5, durationDays = 30, asrMinutes = 0, llmCount = 0, note = "" }) {
    const n = Math.min(50, Math.max(1, Math.round(Number(count) || 1)));
    const cny = Math.max(0.5, Number(amountCny) || 5);
    const days = Math.min(3650, Math.max(1, Math.round(Number(durationDays) || 30)));
    const amountMicro = Math.round(cny * MICRO_PER_CNY);
    // Default 0 = monthly cost-capped unlimited mode (no rigid minute/count cap; protected by ¥5/mo ceiling)
    const derivedAsrMin =
      asrMinutes !== undefined && Number(asrMinutes) > 0
        ? Math.round(Number(asrMinutes))
        : 0;
    const derivedLlm =
      llmCount !== undefined && Number(llmCount) > 0
        ? Math.round(Number(llmCount))
        : 0;
    const cleanNote = String(note || "").trim().slice(0, 80);
    const now = new Date().toISOString();
    const created = [];

    for (let i = 0; i < n; i++) {
      let code = CloudDB.generateVipRedeemCode();
      while (this.findVipRedeemCode(code)) {
        code = CloudDB.generateVipRedeemCode();
      }
      const itemNote = n > 1 && cleanNote ? `${cleanNote} #${i + 1}` : cleanNote;
      this.exec(
        `INSERT INTO vip_redeem_codes (code, note, amount_micro_cny, duration_days, asr_quota_sec, llm_quota_count, status, created_at)
         VALUES (?, ?, ?, ?, ?, ?, 'active', ?)`,
        [code, itemNote, amountMicro, days, derivedAsrMin * 60, derivedLlm, now],
      );
      created.push(this.findVipRedeemCode(code));
    }
    this.flushSync();
    return created;
  }

  updateVipRedeemCode(code, { note, status } = {}) {
    const row = this.findVipRedeemCode(code);
    if (!row) return null;

    let nextNote = row.note || "";
    if (note !== undefined) {
      nextNote = String(note || "").trim().slice(0, 80);
    }

    let nextStatus = row.status || "active";
    if (row.status !== "redeemed" && (status === "active" || status === "revoked")) {
      nextStatus = status;
    }

    this.exec("UPDATE vip_redeem_codes SET note = ?, status = ? WHERE code = ?", [
      nextNote,
      nextStatus,
      row.code,
    ]);
    this.flushSync();
    return this.findVipRedeemCode(row.code);
  }

  findOrCreateGuestUser({ deviceId = "", platform = "" }) {
    const cleanDevice = String(deviceId || "").trim().slice(0, 128);
    const suffix = cleanDevice
      ? crypto.createHash("sha256").update(`tz-guest-v1:${cleanDevice}`).digest("hex").slice(0, 12)
      : crypto.randomBytes(6).toString("hex");
    const guestEmail = `guest-${suffix}@device.typezero.local`;
    const now = new Date().toISOString();

    const existing = this.findUserByEmail(guestEmail);
    if (existing) {
      this.exec(
        "UPDATE users SET last_seen_at = ?, platform = CASE WHEN ? != '' THEN ? ELSE platform END WHERE id = ?",
        [now, platform, platform, existing.id],
      );
      this.flushSync();
      return this.findUserById(existing.id);
    }

    const id = crypto.randomUUID();
    this.exec(
      `INSERT INTO users (
         id, email, google_sub, platform, device_id,
         balance_micro_cny, trial_initial_micro_cny,
         trial_asr_quota_sec, trial_llm_quota_count, trial_expires_at,
         trial_granted, created_at, last_seen_at
       )
       VALUES (?, ?, NULL, ?, ?, 0, 0, 0, 0, NULL, 0, ?, ?)`,
      [id, guestEmail, platform, cleanDevice, now, now],
    );
    this.flushSync();
    return this.findUserById(id);
  }

  redeemVipCode({ code, userId }) {
    const row = this.findVipRedeemCode(code);
    if (!row) {
      return { ok: false, status: 404, error: "兑换码不存在，请核对是否粘贴完整" };
    }
    if (row.status === "revoked") {
      return { ok: false, status: 403, error: "该兑换码已停用" };
    }
    if (row.status === "redeemed") {
      return { ok: false, status: 409, error: "该兑换码已被兑换，无法重复使用" };
    }

    const user = this.findUserById(userId);
    if (!user) {
      return { ok: false, status: 404, error: "账号不存在" };
    }
    if (user.is_banned) {
      return { ok: false, status: 403, error: "该账号已被暂停使用" };
    }

    const nowMs = Date.now();
    const now = new Date(nowMs).toISOString();
    const addMicro = Math.max(0, Number(row.amount_micro_cny || 0));
    const addAsrSec = Math.max(0, Number(row.asr_quota_sec || 0));
    const addLlm = Math.max(0, Number(row.llm_quota_count || 0));

    const prevBalance = Math.max(0, Number(user.balance_micro_cny || 0));
    const prevInitial = Math.max(Number(user.trial_initial_micro_cny || 0), prevBalance);
    const nextBalance = prevBalance + addMicro;
    // Reset denominator on exhaustion OR early top-up (<=10% remaining / >=90% used) so the progress bar
    // resets cleanly instead of permanently inflating the denominator and re-triggering early top-up loops.
    const shouldResetDenominator = prevBalance <= 0 || (prevInitial > 0 && prevBalance <= prevInitial * 0.10);
    const nextInitial = shouldResetDenominator
      ? nextBalance
      : prevInitial + addMicro;
    const prevAsr = Math.max(0, Number(user.trial_asr_quota_sec || 0));
    const prevLlm = Math.max(0, Number(user.trial_llm_quota_count || 0));
    const nextAsrQuotaSec = shouldResetDenominator
      ? addAsrSec
      : (prevAsr === 0 || addAsrSec === 0 ? 0 : prevAsr + addAsrSec);
    const nextLlmQuotaCount = shouldResetDenominator
      ? addLlm
      : (prevLlm === 0 || addLlm === 0 ? 0 : prevLlm + addLlm);

    this.exec(
      `UPDATE vip_redeem_codes
       SET status = 'redeemed', redeemed_by_user_id = ?, redeemed_by_email = ?, redeemed_at = ?
       WHERE code = ? AND status = 'active'`,
      [user.id, user.email, now, row.code],
    );

    // Unused quota naturally carries over forever (trial_expires_at = NULL) until the ¥5 ceiling is exhausted
    this.exec(
      `UPDATE users
       SET balance_micro_cny = ?,
           trial_initial_micro_cny = ?,
           trial_asr_quota_sec = ?,
           trial_llm_quota_count = ?,
           trial_expires_at = NULL,
           trial_granted = 1,
           last_seen_at = ?
       WHERE id = ?`,
      [nextBalance, nextInitial, nextAsrQuotaSec, nextLlmQuotaCount, now, user.id],
    );

    this.flushSync();
    return {
      ok: true,
      user: this.findUserById(user.id),
      codeRow: this.findVipRedeemCode(row.code),
    };
  }

  mergeGuestIntoUser({ guestUserId, targetUserId }) {
    if (!guestUserId || !targetUserId || guestUserId === targetUserId) return null;
    const guest = this.findUserById(guestUserId);
    const target = this.findUserById(targetUserId);
    if (!guest || !target || !CloudDB.isGuestEmail(guest.email)) return target;

    const addBalance = Math.max(0, Number(guest.balance_micro_cny || 0));
    const guestAsrRem = Math.max(0, Number(guest.trial_asr_quota_sec || 0) - Number(guest.asr_seconds_used || 0));
    const guestLlmRem = Math.max(0, Number(guest.trial_llm_quota_count || 0) - Number(guest.llm_requests_used || 0));
    const hasGuestRedemptions = this.listUserVipRedemptions(guest.id, 1).length > 0;

    if (addBalance <= 0 && guestAsrRem <= 0 && guestLlmRem <= 0 && !hasGuestRedemptions) {
      return target;
    }

    const nextBalance = Math.max(0, Number(target.balance_micro_cny || 0)) + addBalance;
    const prevInitial = Math.max(
      Number(target.trial_initial_micro_cny || 0),
      Number(target.balance_micro_cny || 0) + Number(target.total_used_micro_cny || 0),
    );
    const nextInitial = prevInitial + addBalance;
    const guestUnlimited = Number(guest.trial_asr_quota_sec || 0) === 0 && Number(guest.trial_llm_quota_count || 0) === 0;
    const targetUnlimited = Number(target.trial_asr_quota_sec || 0) === 0 && Number(target.trial_llm_quota_count || 0) === 0;
    const nextAsrQuotaSec = guestUnlimited || targetUnlimited ? 0 : Math.max(0, Number(target.trial_asr_quota_sec || 0)) + guestAsrRem;
    const nextLlmQuotaCount = guestUnlimited || targetUnlimited ? 0 : Math.max(0, Number(target.trial_llm_quota_count || 0)) + guestLlmRem;
    const nextExpiresAt = hasGuestRedemptions || addBalance > 0 ? null : target.trial_expires_at;

    this.exec(
      `UPDATE users
       SET balance_micro_cny = ?,
           trial_initial_micro_cny = ?,
           trial_asr_quota_sec = ?,
           trial_llm_quota_count = ?,
           trial_expires_at = ?,
           trial_granted = CASE WHEN ? > 0 THEN 1 ELSE trial_granted END
       WHERE id = ?`,
      [nextBalance, nextInitial, nextAsrQuotaSec, nextLlmQuotaCount, nextExpiresAt, nextBalance, target.id],
    );
    this.exec(
      `UPDATE users
       SET balance_micro_cny = 0, trial_asr_quota_sec = asr_seconds_used, trial_llm_quota_count = llm_requests_used
       WHERE id = ?`,
      [guest.id],
    );
    this.exec(
      `UPDATE vip_redeem_codes
       SET redeemed_by_user_id = ?, redeemed_by_email = ?
       WHERE redeemed_by_user_id = ?`,
      [target.id, target.email, guest.id],
    );
    this.flushSync();
    return this.findUserById(target.id);
  }

  // ---------- VIP Code Applications (User Survey & Request) ----------

  findUserByDeviceId(deviceId) {
    const clean = String(deviceId || "").trim();
    if (!clean) return null;
    const suffix = crypto.createHash("sha256").update(`tz-guest-v1:${clean}`).digest("hex").slice(0, 12);
    const guestEmail = `guest-${suffix}@device.typezero.local`;
    return (
      this.queryOne("SELECT * FROM users WHERE device_id = ? ORDER BY last_seen_at DESC LIMIT 1", [clean]) ||
      this.findUserByEmail(guestEmail)
    );
  }

  createVipCodeApplication({ deviceId = "", userEmail = "", contact = "", occupation = "", useCase = "", reason = "", kind = "monthly" }) {
    const now = new Date().toISOString();
    const cleanKind = kind === "topup" ? "topup" : "monthly";
    this.exec(
      `INSERT INTO vip_code_applications (device_id, user_email, contact, occupation, use_case, reason, kind, status, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', ?)`,
      [
        String(deviceId || "").trim().slice(0, 128),
        String(userEmail || "").trim().slice(0, 120),
        String(contact || "").trim().slice(0, 120),
        String(occupation || "").trim().slice(0, 80),
        String(useCase || "").trim().slice(0, 200),
        String(reason || "").trim().slice(0, 500),
        cleanKind,
        now,
      ],
    );
    this.flushSync();
    return this.queryOne("SELECT * FROM vip_code_applications ORDER BY id DESC LIMIT 1");
  }

  findRecentVipCodeApplication({ deviceId = "", userEmail = "", contact = "", withinDays = 30 } = {}) {
    const cutoff = new Date(Date.now() - Math.max(1, Number(withinDays) || 30) * 86400_000).toISOString();
    const cleanDevice = String(deviceId || "").trim();
    const cleanEmail = String(userEmail || "").trim().toLowerCase();
    const cleanContact = String(contact || "").trim().toLowerCase();

    const clauses = [];
    const params = [cutoff];
    if (cleanDevice) {
      clauses.push("device_id = ?");
      params.push(cleanDevice);
    }
    if (cleanEmail) {
      clauses.push("LOWER(user_email) = ?");
      params.push(cleanEmail);
    }
    if (cleanContact) {
      clauses.push("LOWER(contact) = ?");
      params.push(cleanContact);
    }
    if (clauses.length === 0) return null;

    return this.queryOne(
      `SELECT * FROM vip_code_applications
       WHERE created_at >= ? AND (${clauses.join(" OR ")})
       ORDER BY created_at DESC LIMIT 1`,
      params,
    );
  }

  findLatestVipCodeApplicationForUser({ userEmail = "", deviceId = "" } = {}) {
    const cleanEmail = String(userEmail || "").trim().toLowerCase();
    const cleanDevice = String(deviceId || "").trim();
    if (cleanEmail) {
      return this.queryOne(
        `SELECT * FROM vip_code_applications
         WHERE LOWER(user_email) = ?
         ORDER BY id DESC LIMIT 1`,
        [cleanEmail],
      );
    }
    if (cleanDevice) {
      return this.queryOne(
        `SELECT * FROM vip_code_applications
         WHERE device_id = ?
         ORDER BY id DESC LIMIT 1`,
        [cleanDevice],
      );
    }
    return null;
  }

  findPendingVipCodeApplicationForUser({ userEmail = "", deviceId = "" } = {}) {
    const cleanEmail = String(userEmail || "").trim().toLowerCase();
    const cleanDevice = String(deviceId || "").trim();
    if (cleanEmail) {
      return this.queryOne(
        `SELECT * FROM vip_code_applications
         WHERE LOWER(user_email) = ? AND (status = 'pending' OR status = '' OR status IS NULL)
         ORDER BY id DESC LIMIT 1`,
        [cleanEmail],
      );
    }
    if (cleanDevice) {
      return this.queryOne(
        `SELECT * FROM vip_code_applications
         WHERE device_id = ? AND (status = 'pending' OR status = '' OR status IS NULL)
         ORDER BY id DESC LIMIT 1`,
        [cleanDevice],
      );
    }
    return null;
  }

  findVipCodeApplicationById(id) {
    const num = Number(id);
    if (!Number.isFinite(num) || num <= 0) return null;
    return this.queryOne("SELECT * FROM vip_code_applications WHERE id = ?", [Math.round(num)]);
  }

  markVipCodeApplicationIssued(id, { status = "approved", issuedCode = "", grantedAmountCny = 0, reviewNote = "" } = {}) {
    const row = this.findVipCodeApplicationById(id);
    if (!row) return null;
    const now = new Date().toISOString();
    const cleanAmount = Number.isFinite(Number(grantedAmountCny)) ? Math.max(0, Number(grantedAmountCny)) : 0;
    this.exec(
      "UPDATE vip_code_applications SET status = ?, issued_code = ?, granted_amount_cny = ?, review_note = ?, reviewed_at = ? WHERE id = ?",
      [
        String(status || "approved"),
        String(issuedCode || "").trim(),
        cleanAmount,
        String(reviewNote || "").trim().slice(0, 300),
        now,
        row.id,
      ],
    );
    this.flushSync();
    return this.findVipCodeApplicationById(row.id);
  }

  markVipCodeApplicationRejected(id, { reviewNote = "" } = {}) {
    const row = this.findVipCodeApplicationById(id);
    if (!row) return null;
    const now = new Date().toISOString();
    this.exec(
      "UPDATE vip_code_applications SET status = 'rejected', review_note = ?, reviewed_at = ? WHERE id = ?",
      [String(reviewNote || "").trim().slice(0, 300), now, row.id],
    );
    this.flushSync();
    return this.findVipCodeApplicationById(row.id);
  }

  listVipCodeApplications(limit = 100) {
    return this.queryAll("SELECT * FROM vip_code_applications ORDER BY id DESC LIMIT ?", [limit]);
  }

  insertDiagnosticEvents(events) {
    if (!Array.isArray(events) || events.length === 0) return 0;
    const sql = `
      INSERT INTO diagnostic_events (
        received_at, event_ts, user_id, user_email, device_id,
        app_ver, app_build, os_ver, arch, mode, asr, llm_provider, model, style,
        has_custom_style, live_inline, warm_standby, app_bundle,
        gap_sec, same_app, dialog_ctx_chars, recent_ctx_chars, preceding_chars, selected_chars,
        asr_raw_chars, draft_chars, emitted_chars, box_len, final_chars,
        duration_ms, asr_ms, ttft_ms, llm_total_ms, e2e_ms,
        fast_path, spec_status, guard_hit, finalize_branch, landed, error_code, anomaly_flags
      ) VALUES (
        ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?, ?, ?, ?, ?,
        ?, ?, ?, ?,
        ?, ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?,
        ?, ?, ?, ?, ?, ?, ?
      )
    `;
    let inserted = 0;
    for (const e of events) {
      this.db.run(sql, [
        e.receivedAt, e.eventTs, e.userId, e.userEmail, e.deviceId,
        e.appVer, e.appBuild, e.osVer, e.arch, e.mode, e.asr, e.llmProvider, e.model, e.style,
        e.hasCustomStyle ? 1 : 0, e.liveInline ? 1 : 0, e.warmStandby ? 1 : 0, e.appBundle,
        e.gapSec, e.sameApp ? 1 : 0, e.dialogCtxChars, e.recentCtxChars, e.precedingChars, e.selectedChars,
        e.asrRawChars, e.draftChars, e.emittedChars, e.boxLen, e.finalChars,
        e.durationMs, e.asrMs, e.ttftMs, e.llmTotalMs, e.e2eMs,
        e.fastPath ? 1 : 0, e.specStatus, e.guardHit, e.finalizeBranch, e.landed ? 1 : 0, e.errorCode, e.anomalyFlags,
      ]);
      inserted += 1;
    }
    this.scheduleSave();
    return inserted;
  }

  queryDiagnosticEvents({ query = "", anomalyOnly = false, limit = 100 } = {}) {
    const safeLimit = Math.max(1, Math.min(200, Math.round(Number(limit) || 100)));
    const q = String(query || "").trim().toLowerCase();
    const clauses = [];
    const params = [];
    if (q) {
      const like = `%${q}%`;
      clauses.push(
        "(LOWER(user_email) LIKE ? OR LOWER(device_id) LIKE ? OR LOWER(app_bundle) LIKE ? OR LOWER(guard_hit) LIKE ? OR LOWER(finalize_branch) LIKE ? OR LOWER(error_code) LIKE ? OR LOWER(anomaly_flags) LIKE ?)",
      );
      params.push(like, like, like, like, like, like, like);
    }
    if (anomalyOnly) {
      clauses.push("anomaly_flags != ''");
    }
    const whereSql = clauses.length > 0 ? `WHERE ${clauses.join(" AND ")}` : "";
    const rows = this.queryAll(
      `SELECT * FROM diagnostic_events ${whereSql} ORDER BY id DESC LIMIT ?`,
      [...params, safeLimit],
    );
    const stats = this.queryOne(
      `SELECT COUNT(*) AS total, SUM(CASE WHEN anomaly_flags != '' THEN 1 ELSE 0 END) AS anomalies FROM diagnostic_events ${whereSql}`,
      params,
    );
    return {
      total: Number(stats?.total || 0),
      anomalyCount: Number(stats?.anomalies || 0),
      events: rows,
    };
  }
}

module.exports = { CloudDB, MICRO_PER_CNY };
