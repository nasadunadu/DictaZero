"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const express = require("express");
const nodemailer = require("nodemailer");
let undiciModule = null;
try {
  undiciModule = require("undici");
} catch {
  console.warn("[TypeZero Cloud] undici 不可用，回退到内置 fetch 连接池");
}
const { WebSocketServer, WebSocket } = require("ws");
const { CloudDB, MICRO_PER_CNY } = require("./db");

// ---------- Configuration ----------
const PORT = Number(process.env.PORT || 3890);
const DB_PATH = process.env.DB_PATH || path.join(__dirname, "data", "typezero-cloud.sqlite");
const PUBLIC_BASE_URL = (process.env.PUBLIC_BASE_URL || "https://typezero.mykkai.com").replace(/\/+$/, "");
const JWT_SECRET = process.env.JWT_SECRET || crypto.randomBytes(32).toString("hex");
const ADMIN_TOKEN = process.env.ADMIN_TOKEN || "";

// Upstream provider credentials (NEVER sent to clients!)
const VOLC_SPEECH_API_KEY = (process.env.VOLC_SPEECH_API_KEY || "").trim();
const VOLC_RESOURCE_ID = (process.env.VOLC_RESOURCE_ID || "volc.seedasr.sauc.duration").trim();
const DEEPSEEK_API_KEY = (process.env.DEEPSEEK_API_KEY || "").trim();
const DEEPSEEK_BASE_URL = (process.env.DEEPSEEK_BASE_URL || "https://api.deepseek.com/v1").replace(/\/+$/, "");
const PRIMARY_LLM_MODEL = "deepseek-flash";
const LLM_HEDGE_BASE_URL = (process.env.TYPEZERO_LLM_HEDGE_BASE_URL || "").trim().replace(/\/+$/, "");
const LLM_HEDGE_API_KEY = (process.env.TYPEZERO_LLM_HEDGE_API_KEY || "").trim();
const LLM_HEDGE_MODEL = (process.env.TYPEZERO_LLM_HEDGE_MODEL || "").trim();
const LLM_HEDGE_THINKING_MODE = (process.env.TYPEZERO_LLM_HEDGE_THINKING_MODE || "auto").trim().toLowerCase() || "auto";

function resolveHedgeThinkingMode(rawMode, baseUrl = "", model = "") {
  const mode = String(rawMode || "auto").trim().toLowerCase();
  if (mode === "dashscope" || mode === "deepseek" || mode === "none") {
    return mode;
  }
  const urlLower = String(baseUrl || "").toLowerCase();
  const modelLower = String(model || "").toLowerCase();
  if (
    urlLower.includes("dashscope") ||
    urlLower.includes("aliyuncs.com") ||
    modelLower.startsWith("qwen") ||
    modelLower.includes("qwq")
  ) {
    return "dashscope";
  }
  if (
    urlLower.includes("deepseek") ||
    urlLower.includes("volces.com") ||
    urlLower.includes("volcengine") ||
    urlLower.includes("ark.") ||
    modelLower.startsWith("deepseek") ||
    modelLower.startsWith("doubao") ||
    modelLower.startsWith("ep-")
  ) {
    return "deepseek";
  }
  return "none";
}

function buildLlmUpstreamPayload({ model, thinkingMode, wantStream, maxTokens, messages }) {
  const payload = {
    model,
    stream: wantStream,
    temperature: 0.15,
    max_tokens: maxTokens,
    messages,
  };
  if (thinkingMode === "deepseek") {
    payload.thinking = { type: "disabled" };
  } else if (thinkingMode === "dashscope") {
    payload.enable_thinking = false;
  }
  if (wantStream) {
    payload.stream_options = { include_usage: true };
  }
  return payload;
}

// Google OAuth 2.0 (optional — lights up Google 1-click sign-in when configured)
const GOOGLE_CLIENT_ID = (process.env.GOOGLE_CLIENT_ID || "").trim();
const GOOGLE_CLIENT_SECRET = (process.env.GOOGLE_CLIENT_SECRET || "").trim();

// Email SMTP (optional — sends 6-digit OTP to Gmail / QQ / 163 / Outlook / any email)
const SMTP_HOST = (process.env.SMTP_HOST || "").trim();
const SMTP_PORT = Number(process.env.SMTP_PORT || 465);
const SMTP_USER = (process.env.SMTP_USER || "").trim();
const SMTP_PASS = (process.env.SMTP_PASS || "").trim();
const SMTP_FROM = (process.env.SMTP_FROM || SMTP_USER || "DictaZero <noreply@mykkai.com>").trim();

// Feishu Alert Channels (supports both Feishu App Bot Open API AND Custom Bot Webhook!)
const FEISHU_APP_ID = (process.env.FEISHU_APP_ID || process.env.FEISHU_BOT_APP_ID || "").trim();
const FEISHU_APP_SECRET = (process.env.FEISHU_APP_SECRET || process.env.FEISHU_BOT_APP_SECRET || "").trim();
const FEISHU_RECEIVE_ID = (process.env.FEISHU_RECEIVE_ID || process.env.FEISHU_CLI_NOTIFICATION_RECEIVE_ID || "").trim();
const FEISHU_API_BASE = (process.env.FEISHU_API_BASE || "https://open.feishu.cn").replace(/\/+$/, "");
const FEISHU_WEBHOOK_URL = (process.env.FEISHU_WEBHOOK_URL || "").trim();
const FEISHU_WEBHOOK_SECRET = (process.env.FEISHU_WEBHOOK_SECRET || "").trim();

// Pricing constants (micro-CNY; 100,000 = ¥1.00)
// Seed-ASR 2.0: ~¥0.008/min -> bill 14 micro-CNY/sec (~¥0.0084/min, 300 min ≈ ¥2.52)
const ASR_MICRO_CNY_PER_SEC = 14;
// DeepSeek 4 Flash: ~¥0.0003/req with KV cache -> bill by tokens (min 30 micro-CNY = ¥0.00030/req, 1500 req ≈ ¥0.45)
const LLM_MIN_MICRO_CNY_PER_REQ = 30;

// Known disposable temp-mail domains blocked from free trial abuse
const DISPOSABLE_DOMAINS = new Set([
  "tempmail.com",
  "temp-mail.org",
  "temp-mail.io",
  "guerrillamail.com",
  "guerrillamail.org",
  "guerrillamail.net",
  "10minutemail.com",
  "10minutemail.net",
  "mailinator.com",
  "yopmail.com",
  "yopmail.fr",
  "yopmail.net",
  "trashmail.com",
  "trashmail.me",
  "sharklasers.com",
  "dispostable.com",
  "maildrop.cc",
  "mohmal.com",
  "getnada.com",
  "nada.email",
  "linshi-email.com",
  "bccto.me",
  "chacuo.net",
  "027168.com",
  "mail.tm",
  "mail.gw",
  "emailondeck.com",
  "fakeinbox.com",
  "throwawaymail.com",
  "mintemail.com",
  "spamgourmet.com",
  "burnermail.io",
  "moakt.com",
  "moakt.ws",
  "tmailor.com",
  "tempr.email",
  "dropmail.me",
  "harakirimail.com",
  "mailnesia.com",
  "mytemp.email",
  "snapmail.cc",
  "mvrht.net",
]);

const JWT_TTL_MIN_SEC = 3600;
const JWT_TTL_MAX_SEC = 365 * 86400;
const DEFAULT_JWT_TTL_SEC = 90 * 86400;
const DEFAULT_JWT_REFRESH_REMAINING_SEC = 60 * 86400;

function resolveJwtTtlSec(raw = process.env.TYPEZERO_JWT_TTL_SEC) {
  if (raw === undefined || raw === null || String(raw).trim() === "") {
    return DEFAULT_JWT_TTL_SEC;
  }
  const parsed = Number(raw);
  if (!Number.isFinite(parsed)) return DEFAULT_JWT_TTL_SEC;
  return Math.min(JWT_TTL_MAX_SEC, Math.max(JWT_TTL_MIN_SEC, Math.floor(parsed)));
}

function resolveJwtRefreshRemainingSec(
  raw = process.env.TYPEZERO_JWT_REFRESH_REMAINING_SEC,
  ttlSec = resolveJwtTtlSec(),
) {
  const safeTtl = resolveJwtTtlSec(ttlSec);
  const maxRefresh = Math.max(0, safeTtl - 60);
  if (raw === undefined || raw === null || String(raw).trim() === "") {
    return Math.min(DEFAULT_JWT_REFRESH_REMAINING_SEC, maxRefresh);
  }
  const parsed = Number(raw);
  if (!Number.isFinite(parsed)) {
    return Math.min(DEFAULT_JWT_REFRESH_REMAINING_SEC, maxRefresh);
  }
  return Math.min(maxRefresh, Math.max(0, Math.floor(parsed)));
}

const JWT_TTL_SEC = resolveJwtTtlSec();
const JWT_REFRESH_REMAINING_SEC = resolveJwtRefreshRemainingSec(undefined, JWT_TTL_SEC);

function attachRefreshedTokenHeader(res, token) {
  if (!token || !res || res.headersSent) return;
  res.setHeader("X-TypeZero-Refreshed-Token", token);
  const existingExpose = String(res.getHeader("Access-Control-Expose-Headers") || "").trim();
  if (!existingExpose) {
    res.setHeader("Access-Control-Expose-Headers", "X-TypeZero-Refreshed-Token");
  } else {
    const exposed = existingExpose.split(",").map((s) => s.trim().toLowerCase());
    if (!exposed.includes("x-typezero-refreshed-token")) {
      res.setHeader("Access-Control-Expose-Headers", `${existingExpose}, X-TypeZero-Refreshed-Token`);
    }
  }
}

// ---------- Helpers ----------
function signJwt(payload, expiresInSec = resolveJwtTtlSec()) {
  const hasExplicitTtl = expiresInSec !== undefined && expiresInSec !== null && String(expiresInSec).trim() !== "";
  const ttl = hasExplicitTtl && Number.isFinite(Number(expiresInSec))
    ? Math.floor(Number(expiresInSec))
    : resolveJwtTtlSec();
  const header = Buffer.from(JSON.stringify({ alg: "HS256", typ: "JWT" })).toString("base64url");
  const now = Math.floor(Date.now() / 1000);
  const body = Buffer.from(
    JSON.stringify({ ...payload, iat: now, exp: now + ttl }),
  ).toString("base64url");
  const sig = crypto
    .createHmac("sha256", JWT_SECRET)
    .update(`${header}.${body}`)
    .digest("base64url");
  return `${header}.${body}.${sig}`;
}

function verifyJwtDetailed(token) {
  if (!token || typeof token !== "string") {
    return { ok: false, reason: "invalid", claims: null };
  }
  const parts = token.split(".");
  if (parts.length !== 3) {
    return { ok: false, reason: "invalid", claims: null };
  }
  const [header, body, sig] = parts;
  if (!header || !body || !sig) {
    return { ok: false, reason: "invalid", claims: null };
  }
  const expected = crypto
    .createHmac("sha256", JWT_SECRET)
    .update(`${header}.${body}`)
    .digest("base64url");
  const sigBuf = Buffer.from(sig);
  const expBuf = Buffer.from(expected);
  if (sigBuf.length !== expBuf.length || !crypto.timingSafeEqual(sigBuf, expBuf)) {
    return { ok: false, reason: "invalid", claims: null };
  }
  try {
    const parsed = JSON.parse(Buffer.from(body, "base64url").toString("utf8"));
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
      return { ok: false, reason: "invalid", claims: null };
    }
    if (parsed.exp !== undefined) {
      if (typeof parsed.exp !== "number" || !Number.isFinite(parsed.exp)) {
        return { ok: false, reason: "invalid", claims: null };
      }
      if (parsed.exp <= Math.floor(Date.now() / 1000)) {
        return { ok: false, reason: "expired", claims: null };
      }
    }
    return { ok: true, reason: null, claims: parsed };
  } catch {
    return { ok: false, reason: "invalid", claims: null };
  }
}

function verifyJwt(token) {
  const verified = verifyJwtDetailed(token);
  return verified.ok ? verified.claims : null;
}

function hashOtp(email, code) {
  return crypto
    .createHmac("sha256", JWT_SECRET)
    .update(`${email.trim().toLowerCase()}:${code.trim()}`)
    .digest("hex");
}

// GitHub Release Auto-Update Feed (Stale-While-Revalidate + SQLite persisted for <50ms instant checks in CN & globally)
const GITHUB_REPO = (process.env.GITHUB_REPO || "nasadunadu/DictaZero").trim();
const SITE_DOWNLOADS_DIR = process.env.TYPEZERO_DOWNLOADS_DIR || "/srv/typezero-site/downloads";
const VERSION_CACHE_TTL_MS = 5 * 60 * 1000;
let cachedVersionManifest = null;
let cachedVersionFetchedAt = 0;
let cachedVersionLastAttemptAt = 0;
let cachedVersionBackoffUntil = 0;
let cachedVersionFailureCount = 0;
let inflightVersionRefresh = null;

function compareNumericSemverDesc(a, b) {
  const pa = String(a || "").split(".").map((n) => Number.parseInt(n, 10) || 0);
  const pb = String(b || "").split(".").map((n) => Number.parseInt(n, 10) || 0);
  const len = Math.max(pa.length, pb.length);
  for (let i = 0; i < len; i += 1) {
    const diff = (pb[i] || 0) - (pa[i] || 0);
    if (diff !== 0) return diff;
  }
  return 0;
}

function resolveLocalWindowsFallback(downloadsDir, publicBaseUrl, githubRepo) {
  try {
    if (!downloadsDir || !fs.existsSync(downloadsDir)) return null;
    const entries = fs.readdirSync(downloadsDir);
    const candidates = [];
    for (const name of entries) {
      const m = /^(DictaZero|TypeZero)-v(\d+\.\d+\.\d+)-Windows-x64-setup\.exe$/i.exec(name);
      if (m) {
        candidates.push({ prefix: m[1], version: m[2], tag: `v${m[2]}`, fileName: name });
      }
    }
    if (candidates.length === 0) return null;
    candidates.sort((a, b) => compareNumericSemverDesc(a.version, b.version));
    const best = candidates[0];
    const setupPath = path.join(downloadsDir, best.fileName);
    const sizeBytes = Number(fs.statSync(setupPath).size || 0);
    const base = String(publicBaseUrl || "").replace(/\/+$/, "");
    const setupUrl = `${base}/downloads/${best.fileName}`;
    const fallbackSetupUrl = githubRepo
      ? `https://github.com/${githubRepo}/releases/download/${best.tag}/${best.fileName}`
      : setupUrl;
    const portableName = `${best.prefix || "DictaZero"}-${best.tag}-Windows-x64-portable.zip`;
    const portableUrl = fs.existsSync(path.join(downloadsDir, portableName))
      ? `${base}/downloads/${portableName}`
      : "";
    let sha256 = "";
    const shaPath = path.join(downloadsDir, `${best.fileName}.sha256`);
    if (fs.existsSync(shaPath)) {
      sha256 = extractSha256FromText(fs.readFileSync(shaPath, "utf8"));
    }
    return {
      version: best.version,
      tag: best.tag,
      setupUrl,
      fallbackSetupUrl,
      portableUrl,
      fileName: best.fileName,
      sizeBytes,
      sha256,
    };
  } catch {
    return null;
  }
}

function extractSha256FromText(text) {
  const m = String(text || "").match(/\b([a-f0-9]{64})\b/i);
  return m ? m[1].toLowerCase() : "";
}

function extractSha256FromDigest(digest) {
  const raw = String(digest || "").trim();
  const m = raw.match(/^(?:sha256:)?([a-f0-9]{64})$/i);
  return m ? m[1].toLowerCase() : "";
}

function readLocalSha256Sidecar(downloadsDir, fileName) {
  if (!downloadsDir || !fileName) return "";
  try {
    const shaPath = path.join(downloadsDir, `${fileName}.sha256`);
    if (fs.existsSync(shaPath)) {
      return extractSha256FromText(fs.readFileSync(shaPath, "utf8"));
    }
  } catch {
    // Non-fatal
  }
  return "";
}

/**
 * 5-tier resilient SHA-256 resolver for release assets:
 * 1) Local ECS downloads/<file>.sha256 sidecar (0ms, zero network)
 * 2) GitHub Releases API native asset.digest (`sha256:<hex>`, zero extra HTTP)
 * 3) Release notes body text
 * 4) Remote GitHub `.sha256` asset fetch (6s timeout)
 * 5) Previous cached valid SHA-256 for the exact same tag (prevents cache poisoning on transient timeout)
 */
async function resolveAssetSha256({
  downloadsDir,
  asset,
  shaAsset,
  releaseBody,
  readShaAssetFn,
  prevSameTagSha,
}) {
  const localSha = readLocalSha256Sidecar(downloadsDir, asset?.name);
  if (localSha) return localSha;

  const digestSha = extractSha256FromDigest(asset?.digest);
  if (digestSha) return digestSha;

  const bodySha = extractSha256FromText(releaseBody);
  if (bodySha) return bodySha;

  if (shaAsset && typeof readShaAssetFn === "function") {
    const remoteSha = extractSha256FromText(await readShaAssetFn(shaAsset));
    if (remoteSha) return remoteSha;
  }

  return extractSha256FromText(prevSameTagSha);
}

function fetchWithTimeout(url, opts = {}, timeoutMs = 4500) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  return fetch(url, { ...opts, signal: controller.signal }).finally(() => clearTimeout(timer));
}

function readCachedManifestState(db) {
  if (db && typeof db === "object") {
    return {
      manifest: db._cachedVersionManifest || null,
      fetchedAt: Number(db._cachedVersionFetchedAt || 0),
      lastAttemptAt: Number(db._cachedVersionLastAttemptAt || 0),
      backoffUntil: Number(db._cachedVersionBackoffUntil || 0),
      failureCount: Number(db._cachedVersionFailureCount || 0),
      inflight: db._inflightVersionRefresh || null,
    };
  }
  return {
    manifest: cachedVersionManifest,
    fetchedAt: cachedVersionFetchedAt,
    lastAttemptAt: cachedVersionLastAttemptAt,
    backoffUntil: cachedVersionBackoffUntil,
    failureCount: cachedVersionFailureCount,
    inflight: inflightVersionRefresh,
  };
}

function writeCachedManifestState(db, patch) {
  if (db && typeof db === "object") {
    if ("manifest" in patch) db._cachedVersionManifest = patch.manifest;
    if ("fetchedAt" in patch) db._cachedVersionFetchedAt = patch.fetchedAt;
    if ("lastAttemptAt" in patch) db._cachedVersionLastAttemptAt = patch.lastAttemptAt;
    if ("backoffUntil" in patch) db._cachedVersionBackoffUntil = patch.backoffUntil;
    if ("failureCount" in patch) db._cachedVersionFailureCount = patch.failureCount;
    if ("inflight" in patch) db._inflightVersionRefresh = patch.inflight;
    return;
  }
  if ("manifest" in patch) cachedVersionManifest = patch.manifest;
  if ("fetchedAt" in patch) cachedVersionFetchedAt = patch.fetchedAt;
  if ("lastAttemptAt" in patch) cachedVersionLastAttemptAt = patch.lastAttemptAt;
  if ("backoffUntil" in patch) cachedVersionBackoffUntil = patch.backoffUntil;
  if ("failureCount" in patch) cachedVersionFailureCount = patch.failureCount;
  if ("inflight" in patch) inflightVersionRefresh = patch.inflight;
}

const VERSION_FORCE_REFRESH_MIN_INTERVAL_MS = 65_000;
const VERSION_EMPTY_SHA_REFRESH_MIN_INTERVAL_MS = 10_000;
const VERSION_FAILURE_BACKOFF_BASE_MS = 15_000;
const VERSION_FAILURE_BACKOFF_MAX_MS = 5 * 60_000;

async function refreshReleaseManifestFromGitHub(
  db,
  {
    githubApiBaseUrl = "https://api.github.com",
    nowFn = Date.now,
    fetchTimeoutMs = 4500,
  } = {},
) {
  const curState = readCachedManifestState(db);
  if (curState.inflight) {
    return curState.inflight;
  }
  const attemptAt = nowFn();
  writeCachedManifestState(db, { lastAttemptAt: attemptAt });

  const cleanApiBase = String(githubApiBaseUrl || "https://api.github.com").replace(/\/+$/, "");
  const ghHeaders = {
    Accept: "application/vnd.github+json",
    "User-Agent": "typezero-cloud-updater/1.0",
    ...(process.env.GITHUB_TOKEN ? { Authorization: `Bearer ${process.env.GITHUB_TOKEN}` } : {}),
  };
  const refreshPromise = (async () => {
    try {
      const resp = await fetchWithTimeout(
        `${cleanApiBase}/repos/${GITHUB_REPO}/releases/latest`,
        { headers: ghHeaders },
        fetchTimeoutMs,
      );
      if (!resp.ok) {
        const errNow = nowFn();
        const st = readCachedManifestState(db);
        const fails = Number(st.failureCount || 0) + 1;
        let until = errNow + Math.min(VERSION_FAILURE_BACKOFF_MAX_MS, VERSION_FAILURE_BACKOFF_BASE_MS * (2 ** (fails - 1)));
        const remaining = resp.headers.get("x-ratelimit-remaining");
        const resetSec = Number(resp.headers.get("x-ratelimit-reset"));
        const retryAfterSec = Number(resp.headers.get("retry-after"));
        if ((resp.status === 403 || resp.status === 429) && remaining === "0" && resetSec > 0) {
          const resetMs = resetSec > 1e11 ? resetSec : resetSec * 1000;
          until = Math.max(until, resetMs);
        }
        if (retryAfterSec > 0) {
          until = Math.max(until, errNow + retryAfterSec * 1000);
        }
        writeCachedManifestState(db, { lastAttemptAt: errNow, failureCount: fails, backoffUntil: until });
        const httpErr = new Error(`GitHub releases API HTTP ${resp.status}`);
        httpErr._backoffRecorded = true;
        throw httpErr;
      }
      const rel = await resp.json();
    const tag = String(rel.tag_name || "").trim();
    const version = tag.replace(/^v/i, "");
    const assets = Array.isArray(rel.assets) ? rel.assets : [];

    const findAssetIn = (list, re) => (Array.isArray(list) ? list : []).find((a) => re.test(String(a.name || "")));
    let macRel = rel;
    let macDmg = findAssetIn(assets, /macOS-arm64\.dmg$/i);
    let macShaAsset = findAssetIn(assets, /macOS-arm64\.dmg\.sha256$/i);
    let winRel = rel;
    let winSetup = findAssetIn(assets, /Windows-x64-setup\.exe$/i);
    let winSetupShaAsset = findAssetIn(assets, /Windows-x64-setup\.exe\.sha256$/i);
    let winPortable = findAssetIn(assets, /Windows-x64-portable\.zip$/i);

    // When a macOS-only (or Windows-only) release ships, keep the other platform pointing
    // to its most recent stable release so website / updater links never break.
    if (!winSetup || !macDmg) {
      try {
        const listResp = await fetchWithTimeout(
          `${cleanApiBase}/repos/${GITHUB_REPO}/releases?per_page=30`,
          { headers: ghHeaders },
          fetchTimeoutMs,
        );
        if (listResp.ok) {
          const releases = await listResp.json();
          if (Array.isArray(releases)) {
            for (const candidate of releases) {
              if (!candidate || candidate.draft || candidate.prerelease) continue;
              const candAssets = Array.isArray(candidate.assets) ? candidate.assets : [];
              if (!macDmg) {
                const candMac = findAssetIn(candAssets, /macOS-arm64\.dmg$/i);
                if (candMac) {
                  macRel = candidate;
                  macDmg = candMac;
                  macShaAsset = findAssetIn(candAssets, /macOS-arm64\.dmg\.sha256$/i);
                }
              }
              if (!winSetup) {
                const candWin = findAssetIn(candAssets, /Windows-x64-setup\.exe$/i);
                if (candWin) {
                  winRel = candidate;
                  winSetup = candWin;
                  winSetupShaAsset = findAssetIn(candAssets, /Windows-x64-setup\.exe\.sha256$/i);
                  winPortable = findAssetIn(candAssets, /Windows-x64-portable\.zip$/i);
                }
              }
              if (macDmg && winSetup) break;
            }
          }
        }
      } catch {
        // Non-fatal: fall through to cached manifest fallback below
      }
    }

    const checkEcsMirror = (filename) => {
      if (!filename) return "";
      try {
        if (fs.existsSync(path.join(SITE_DOWNLOADS_DIR, filename))) {
          return `${PUBLIC_BASE_URL}/downloads/${filename}`;
        }
      } catch {
        // Non-fatal
      }
      return "";
    };

    const readShaAsset = async (asset) => {
      if (!asset?.browser_download_url) return "";
      try {
        const r = await fetchWithTimeout(
          asset.browser_download_url,
          { headers: { "User-Agent": "typezero-cloud-updater/1.0" } },
          6000,
        );
        if (!r.ok) return "";
        return extractSha256FromText(await r.text());
      } catch {
        return "";
      }
    };

    const macTag = String(macRel?.tag_name || tag).trim();
    const winTag = String(winRel?.tag_name || tag).trim();
    const priorManifest = readCachedManifestState(db).manifest;
    const prevMac = priorManifest?.macos;
    const prevWin = priorManifest?.windows;
    const prevMacSameTagSha = prevMac && prevMac.tag === macTag ? prevMac.sha256 : "";
    const prevWinSameTagSha = prevWin && prevWin.tag === winTag ? prevWin.sha256 : "";

    const [macSha, winSha] = await Promise.all([
      resolveAssetSha256({
        downloadsDir: SITE_DOWNLOADS_DIR,
        asset: macDmg,
        shaAsset: macShaAsset,
        releaseBody: macRel?.body,
        readShaAssetFn: readShaAsset,
        prevSameTagSha: prevMacSameTagSha,
      }),
      resolveAssetSha256({
        downloadsDir: SITE_DOWNLOADS_DIR,
        asset: winSetup,
        shaAsset: winSetupShaAsset,
        releaseBody: "",
        readShaAssetFn: readShaAsset,
        prevSameTagSha: prevWinSameTagSha,
      }),
    ]);

    const ecsMacUrl = checkEcsMirror(macDmg?.name);
    const ecsWinSetupUrl = checkEcsMirror(winSetup?.name);
    const ecsWinPortableUrl = checkEcsMirror(winPortable?.name);

    const primaryMacUrl = ecsMacUrl || macDmg?.browser_download_url || "";
    const secondaryMacUrl =
      macDmg?.browser_download_url && macDmg.browser_download_url !== primaryMacUrl
        ? macDmg.browser_download_url
        : "";
    const primaryWinSetupUrl = ecsWinSetupUrl || winSetup?.browser_download_url || "";
    const secondaryWinSetupUrl =
      winSetup?.browser_download_url && winSetup.browser_download_url !== primaryWinSetupUrl
        ? winSetup.browser_download_url
        : "";

    const macosEntry = macDmg
      ? {
          version: macTag.replace(/^v/i, ""),
          tag: macTag,
          dmgUrl: primaryMacUrl,
          fallbackDmgUrl: secondaryMacUrl,
          fileName: macDmg.name || `DictaZero-${macTag}-macOS-arm64.dmg`,
          sizeBytes: Number(macDmg.size || 0),
          sha256: macSha,
        }
      : prevMac && prevMac.dmgUrl
        ? prevMac
        : {
            version: macTag.replace(/^v/i, ""),
            tag: macTag,
            dmgUrl: "",
            fallbackDmgUrl: "",
            fileName: `DictaZero-${macTag}-macOS-arm64.dmg`,
            sizeBytes: 0,
            sha256: "",
          };

    const localWinFallback = !winSetup
      ? resolveLocalWindowsFallback(SITE_DOWNLOADS_DIR, PUBLIC_BASE_URL, GITHUB_REPO)
      : null;

    const windowsEntry = winSetup
      ? {
          version: winTag.replace(/^v/i, ""),
          tag: winTag,
          setupUrl: primaryWinSetupUrl,
          fallbackSetupUrl: secondaryWinSetupUrl,
          portableUrl: ecsWinPortableUrl || winPortable?.browser_download_url || "",
          fileName: winSetup.name || `TypeZero-${winTag}-Windows-x64-setup.exe`,
          sizeBytes: Number(winSetup.size || 0),
          sha256: winSha,
        }
      : prevWin && prevWin.setupUrl
        ? prevWin
        : localWinFallback || {
            version: winTag.replace(/^v/i, ""),
            tag: winTag,
            setupUrl: "",
            fallbackSetupUrl: "",
            portableUrl: "",
            fileName: `TypeZero-${winTag}-Windows-x64-setup.exe`,
            sizeBytes: 0,
            sha256: "",
          };

    const manifest = {
      ok: true,
      version,
      tag,
      name: String(rel.name || `DictaZero ${tag}`),
      publishedAt: rel.published_at || "",
      releaseNotes: String(rel.body || "").slice(0, 2400),
      releaseUrl: String(rel.html_url || `https://github.com/${GITHUB_REPO}/releases/tag/${tag}`),
      macos: macosEntry,
      windows: windowsEntry,
    };
    const doneNow = nowFn();
    writeCachedManifestState(db, {
      manifest,
      fetchedAt: doneNow,
      lastAttemptAt: doneNow,
      failureCount: 0,
      backoffUntil: 0,
    });
    if (db && typeof db.setSetting === "function") {
      try {
        db.setSetting("cached_version_manifest_json", JSON.stringify(manifest));
      } catch {
        // Non-fatal
      }
    }
    return manifest;
    } catch (err) {
      if (!err || !err._backoffRecorded) {
        const errNow = nowFn();
        const st = readCachedManifestState(db);
        const fails = Number(st.failureCount || 0) + 1;
        const until = errNow + Math.min(VERSION_FAILURE_BACKOFF_MAX_MS, VERSION_FAILURE_BACKOFF_BASE_MS * (2 ** (fails - 1)));
        writeCachedManifestState(db, { lastAttemptAt: errNow, failureCount: fails, backoffUntil: until });
      }
      throw err;
    }
  })().finally(() => {
    writeCachedManifestState(db, { inflight: null });
  });
  writeCachedManifestState(db, { inflight: refreshPromise });
  return refreshPromise;
}

async function getLatestReleaseManifest(
  db,
  {
    forceRefresh = false,
    waitSync = false,
    minForceRefreshIntervalMs = VERSION_FORCE_REFRESH_MIN_INTERVAL_MS,
    minEmptyShaRefreshIntervalMs = VERSION_EMPTY_SHA_REFRESH_MIN_INTERVAL_MS,
    githubApiBaseUrl = "https://api.github.com",
    nowFn = Date.now,
    fetchTimeoutMs = 4500,
  } = {},
) {
  let state = readCachedManifestState(db);
  if (!state.manifest && db && typeof db.getSetting === "function") {
    try {
      const saved = db.getSetting("cached_version_manifest_json", "");
      if (saved) {
        const parsed = JSON.parse(saved);
        if (parsed && parsed.version) {
          writeCachedManifestState(db, { manifest: parsed });
          state = readCachedManifestState(db);
        }
      }
    } catch {
      // Ignore corrupt persisted cache
    }
  }

  const now = nowFn();
  const ageMs = state.fetchedAt > 0 ? now - state.fetchedAt : Infinity;
  const isStale = !state.manifest || ageMs >= VERSION_CACHE_TTL_MS;
  const sinceAttemptMs = state.lastAttemptAt > 0 ? now - state.lastAttemptAt : Infinity;
  const inBackoff = now < Number(state.backoffUntil || 0);
  const cachedHasValidMacSha = /^[a-f0-9]{64}$/i.test(String(state.manifest?.macos?.sha256 || ""));
  const minEmptyMs = Math.max(0, Number(minEmptyShaRefreshIntervalMs));
  const minIntervalMs = cachedHasValidMacSha
    ? Math.max(0, Number(minForceRefreshIntervalMs))
    : minEmptyMs;
  const withinForceCooldown = Boolean(state.manifest && (inBackoff || sinceAttemptMs < minIntervalMs));
  const refreshOpts = { githubApiBaseUrl, nowFn, fetchTimeoutMs };

  if (waitSync) {
    if (withinForceCooldown && !state.inflight) {
      return state.manifest;
    }
    if (!state.manifest && inBackoff && !state.inflight) {
      throw new Error("GitHub releases API temporarily in backoff cooldown");
    }
    try {
      return await refreshReleaseManifestFromGitHub(db, refreshOpts);
    } catch (err) {
      const latest = readCachedManifestState(db).manifest;
      if (latest) return latest;
      throw err;
    }
  }

  // Instant Stale-While-Revalidate: return cached manifest in <50ms, refresh GitHub asynchronously
  if (state.manifest) {
    if (((forceRefresh && !withinForceCooldown) || isStale) && !inBackoff && sinceAttemptMs >= minEmptyMs) {
      refreshReleaseManifestFromGitHub(db, refreshOpts).catch(() => {});
    }
    return state.manifest;
  }

  if (inBackoff && !state.inflight) {
    throw new Error("GitHub releases API temporarily in backoff cooldown");
  }

  return refreshReleaseManifestFromGitHub(db, refreshOpts);
}

function isVoucherCodeFormat(raw) {
  if (typeof raw !== "string") return false;
  const clean = raw.trim().toUpperCase();
  return /^TZ-[A-Z0-9]{4,}(?:-[A-Z0-9]{4,})*$/.test(clean);
}

function isVipRedeemCodeFormat(raw) {
  if (typeof raw !== "string") return false;
  const clean = raw.trim().toUpperCase();
  return /^TZV-[A-Z0-9]{4,}(?:-[A-Z0-9]{4,})*$/.test(clean);
}

function formatVipRedeemPublic(row) {
  if (!row) return null;
  const amountMicro = Number(row.amount_micro_cny || 0);
  const asrSec = Number(row.asr_quota_sec || 0);
  const llmCount = Number(row.llm_quota_count || 0);
  const durationDays = Math.max(1, Math.round(Number(row.duration_days || 30)));
  return {
    code: row.code,
    note: row.note || "",
    amountCny: Number((amountMicro / MICRO_PER_CNY).toFixed(2)),
    durationDays,
    monthlyUnlimited: asrSec <= 0 && llmCount <= 0,
    asrMinutes: Math.round(asrSec / 60),
    llmCount,
    status: row.status || "active",
    redeemed: row.status === "redeemed",
    revoked: row.status === "revoked",
    redeemedByUserId: row.redeemed_by_user_id || null,
    redeemedByEmail: row.redeemed_by_email || null,
    redeemedAt: row.redeemed_at || null,
    createdAt: row.created_at,
  };
}

function formatVoucherPublic(row) {
  if (!row) return null;
  const quotaSec = Number(row.quota_seconds || 0);
  const usedSec = Number(row.used_seconds || 0);
  const remSec = Math.max(0, quotaSec - usedSec);
  const status = row.status || "active";
  return {
    code: row.code,
    note: row.note || "",
    quotaSeconds: Number(quotaSec.toFixed(1)),
    usedSeconds: Number(usedSec.toFixed(1)),
    remainingSeconds: Number(remSec.toFixed(1)),
    quotaMinutes: Number((quotaSec / 60).toFixed(1)),
    usedMinutes: Number((usedSec / 60).toFixed(1)),
    remainingMinutes: Number((remSec / 60).toFixed(1)),
    sessionCount: Number(row.session_count || 0),
    status,
    exhausted: remSec <= 0,
    revoked: status !== "active",
    notifiedExhausted: Boolean(row.notified_exhausted),
    activated: Boolean(row.activated_at || Number(row.session_count || 0) > 0 || usedSec > 0),
    activatedAt: row.activated_at || row.last_used_at || null,
    createdAt: row.created_at,
    lastUsedAt: row.last_used_at || null,
  };
}

function maskWebhookUrl(url) {
  const s = String(url || "").trim();
  if (!s) return "";
  if (s.length <= 28) return "***";
  return `${s.slice(0, 36)}...${s.slice(-6)}`;
}

function feishuReceiveIdType(receiveId) {
  const id = String(receiveId || "").trim();
  if (/^ou_/.test(id)) return "open_id";
  if (/^oc_/.test(id)) return "chat_id";
  if (/^on_/.test(id)) return "union_id";
  if (/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(id)) return "email";
  return "chat_id";
}

function buildFeishuCardObject({ title, template = "orange", markdown }) {
  return {
    header: {
      title: { tag: "plain_text", content: title },
      template,
    },
    elements: [
      {
        tag: "markdown",
        content: markdown,
      },
    ],
  };
}

async function postFeishuAppBotCard({ appId, appSecret, receiveId, title, template = "orange", markdown }) {
  const tokResp = await fetchWithTimeout(`${FEISHU_API_BASE}/open-apis/auth/v3/tenant_access_token/internal`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ app_id: appId, app_secret: appSecret }),
  }, 10_000);
  const tokJson = await tokResp.json();
  if (!tokResp.ok || Number(tokJson.code) !== 0 || !tokJson.tenant_access_token) {
    throw new Error(`Feishu auth failed: ${tokJson.msg || tokResp.status}`);
  }

  const receiveIdType = feishuReceiveIdType(receiveId);
  const card = buildFeishuCardObject({ title, template, markdown });
  const msgResp = await fetchWithTimeout(
    `${FEISHU_API_BASE}/open-apis/im/v1/messages?receive_id_type=${encodeURIComponent(receiveIdType)}`,
    {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        Authorization: `Bearer ${tokJson.tenant_access_token}`,
      },
      body: JSON.stringify({
        receive_id: receiveId,
        msg_type: "interactive",
        content: JSON.stringify(card),
      }),
    },
    10_000,
  );
  const msgJson = await msgResp.json();
  if (!msgResp.ok || Number(msgJson.code) !== 0) {
    throw new Error(`Feishu send failed: ${msgJson.msg || msgResp.status}`);
  }
  return { sent: true, channel: "app_bot", messageId: msgJson?.data?.message_id || "" };
}

async function postFeishuCard({ webhookUrl, secret = "", title, template = "orange", markdown }) {
  const url = String(webhookUrl || "").trim();
  if (!url) {
    return { sent: false, reason: "FEISHU_WEBHOOK_URL 未配置" };
  }
  const payload = {
    msg_type: "interactive",
    card: buildFeishuCardObject({ title, template, markdown }),
  };
  const cleanSecret = String(secret || "").trim();
  if (cleanSecret) {
    const timestamp = String(Math.floor(Date.now() / 1000));
    const sign = crypto
      .createHmac("sha256", `${timestamp}\n${cleanSecret}`)
      .update("")
      .digest("base64");
    payload.timestamp = timestamp;
    payload.sign = sign;
  }
  const resp = await fetchWithTimeout(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  }, 10_000);
  const text = await resp.text();
  if (!resp.ok) {
    throw new Error(`Feishu HTTP ${resp.status}: ${text.slice(0, 160)}`);
  }
  try {
    const parsed = JSON.parse(text);
    const code = parsed.code ?? parsed.StatusCode ?? 0;
    if (Number(code) !== 0) {
      throw new Error(parsed.msg || parsed.StatusMessage || `Feishu code ${code}`);
    }
  } catch (err) {
    if (err instanceof SyntaxError) return { sent: true };
    throw err;
  }
  return { sent: true };
}

function evaluateUserTrial(row, nowMs = Date.now()) {
  const balanceMicro = Math.max(0, Number(row.balance_micro_cny || 0));
  const usedMicro = Math.max(0, Number(row.total_used_micro_cny || 0));
  const asrUsedSec = Math.max(0, Number(row.asr_seconds_used || 0));
  const llmUsedCount = Math.max(0, Number(row.llm_requests_used || 0));
  const asrQuotaSec = Math.max(0, Number(row.trial_asr_quota_sec ?? 18_000));
  const llmQuotaCount = Math.max(0, Number(row.trial_llm_quota_count ?? 1500));
  const monthlyUnlimited = asrQuotaSec <= 0 && llmQuotaCount <= 0;
  const initialMicro = Math.max(
    Number(row.trial_initial_micro_cny || 0),
    monthlyUnlimited ? balanceMicro : balanceMicro + usedMicro,
    0,
  );
  const expiresAt = row.trial_expires_at ? String(row.trial_expires_at) : null;
  const expiresMs = expiresAt ? Date.parse(expiresAt) : NaN;
  const hasExpiry = Number.isFinite(expiresMs) && expiresMs > 0;
  const isExpired = hasExpiry && nowMs >= expiresMs;
  const daysRemaining = hasExpiry ? Math.max(0, Math.ceil((expiresMs - nowMs) / 86400_000)) : null;

  const asrRemainingSec = asrQuotaSec > 0 ? Math.max(0, asrQuotaSec - asrUsedSec) : 0;
  const llmRemainingCount = llmQuotaCount > 0 ? Math.max(0, llmQuotaCount - llmUsedCount) : 0;

  if (!row.trial_granted && balanceMicro <= 0) {
    return {
      status: "not_granted",
      monthlyUnlimited,
      canUseAsr: false,
      canUseLlm: false,
      remainingPercent: 0,
      daysRemaining: 0,
      expiresAt,
      asrUsedMinutes: Number((asrUsedSec / 60).toFixed(1)),
      asrQuotaMinutes: Math.round(asrQuotaSec / 60),
      asrRemainingMinutes: 0,
      llmUsedCount,
      llmQuotaCount,
      llmRemainingCount: 0,
    };
  }

  const budgetExhausted = balanceMicro <= 0;
  const asrExhausted = budgetExhausted || (asrQuotaSec > 0 && asrRemainingSec <= 0);
  const llmExhausted = budgetExhausted || (llmQuotaCount > 0 && llmRemainingCount <= 0);
  const fullyExhausted = budgetExhausted || (asrExhausted && llmExhausted);

  const asrPct = asrQuotaSec > 0 ? Math.max(0, Math.min(1, asrRemainingSec / asrQuotaSec)) : 1;
  const llmPct = llmQuotaCount > 0 ? Math.max(0, Math.min(1, llmRemainingCount / llmQuotaCount)) : 1;
  const budgetPct = initialMicro > 0 ? Math.max(0, Math.min(1, balanceMicro / initialMicro)) : 0;

  let status = "active";
  let remainingPercent = Math.max(1, Math.round((monthlyUnlimited ? budgetPct : Math.min(asrPct, llmPct, budgetPct)) * 100));

  if (isExpired) {
    status = "expired";
    remainingPercent = 0;
  } else if (fullyExhausted || asrExhausted) {
    status = "exhausted";
    remainingPercent = 0;
  } else if (remainingPercent <= 20 || (daysRemaining !== null && daysRemaining <= 5)) {
    status = "low";
  }

  return {
    status,
    monthlyUnlimited,
    canUseAsr: !isExpired && !asrExhausted && !row.is_banned,
    canUseLlm: !isExpired && !llmExhausted && !row.is_banned,
    remainingPercent,
    daysRemaining,
    expiresAt,
    asrUsedMinutes: Number((asrUsedSec / 60).toFixed(1)),
    asrQuotaMinutes: Math.round(asrQuotaSec / 60),
    asrRemainingMinutes: Number((asrRemainingSec / 60).toFixed(1)),
    llmUsedCount,
    llmQuotaCount,
    llmRemainingCount,
  };
}

function formatVipApplicationPublic(row) {
  if (!row) return null;
  return {
    id: Number(row.id),
    kind: row.kind || "monthly",
    status: row.status || "pending",
    occupation: row.occupation || "",
    useCase: row.use_case || "",
    reason: row.reason || "",
    reviewNote: row.review_note || "",
    grantedAmountCny: Number(row.granted_amount_cny || 0),
    createdAt: row.created_at || null,
    reviewedAt: row.reviewed_at || null,
  };
}

function formatUserPublic(row, redemptions = undefined, latestApplication = undefined) {
  if (!row) return null;
  const trial = evaluateUserTrial(row);
  const payload = {
    id: row.id,
    email: row.email,
    isGuest: CloudDB.isGuestEmail(row.email),
    balanceCny: Number((row.balance_micro_cny / MICRO_PER_CNY).toFixed(4)),
    balanceMicroCny: Number(row.balance_micro_cny),
    totalUsedCny: Number((row.total_used_micro_cny / MICRO_PER_CNY).toFixed(4)),
    asrSecondsUsed: Math.round(Number(row.asr_seconds_used || 0)),
    llmRequestsUsed: Number(row.llm_requests_used || 0),
    trialGranted: Boolean(row.trial_granted),
    isBanned: Boolean(row.is_banned),
    createdAt: row.created_at,
    trial,
  };
  if (Array.isArray(redemptions)) {
    payload.redemptions = redemptions;
  }
  if (latestApplication) {
    payload.latestApplication = formatVipApplicationPublic(latestApplication);
  }
  return payload;
}

function isValidEmail(email) {
  if (typeof email !== "string") return false;
  const trimmed = email.trim().toLowerCase();
  if (trimmed.length < 5 || trimmed.length > 120) return false;
  return /^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(trimmed);
}

function isDisposableEmail(email) {
  const domain = email.trim().toLowerCase().split("@")[1] || "";
  return DISPOSABLE_DOMAINS.has(domain);
}

function getClientIp(req) {
  // Rely on Express `trust proxy` (set to 1) instead of trusting raw client-spoofable X-Forwarded-For headers.
  return String(req.ip || req.socket?.remoteAddress || "unknown").trim();
}

// In-memory rate limiters & Google desktop polling sessions
const rateWindows = new Map(); // key -> { timestamps: number[], windowMs: number }
function checkRateLimit(key, maxCount, windowMs, now = Date.now()) {
  let entry = rateWindows.get(key);
  if (!entry) {
    entry = { timestamps: [], windowMs };
    rateWindows.set(key, entry);
  } else if (windowMs > entry.windowMs) {
    entry.windowMs = windowMs;
  }
  const bucket = entry.timestamps;
  while (bucket.length > 0 && now - bucket[0] > windowMs) {
    bucket.shift();
  }
  if (bucket.length >= maxCount) return false;
  bucket.push(now);
  return true;
}

function releaseRateLimit(key) {
  const entry = rateWindows.get(key);
  if (!entry || !Array.isArray(entry.timestamps) || entry.timestamps.length === 0) return;
  entry.timestamps.pop();
  if (entry.timestamps.length === 0) rateWindows.delete(key);
}

function pruneRateWindows(now = Date.now()) {
  for (const [k, entry] of rateWindows.entries()) {
    const win = Math.max(1_000, Number(entry.windowMs || 120_000));
    const bucket = entry.timestamps;
    while (bucket.length > 0 && now - bucket[0] > win) bucket.shift();
    if (bucket.length === 0) rateWindows.delete(k);
  }
}

const activeLlmConcurrency = new Map();
const activeAsrConcurrency = new Map();
const recentAsrFinishGrace = new Map(); // userId -> expiresAtMs (allows final sentence LLM polish right after ASR exhausts quota)
const googleSessions = new Map(); // sessionId -> { status, deviceId, platform, token, user, expiresAt }

setInterval(() => {
  const now = Date.now();
  for (const [k, s] of googleSessions.entries()) {
    if (s.expiresAt < now) googleSessions.delete(k);
  }
  for (const [k, exp] of recentAsrFinishGrace.entries()) {
    if (exp < now) recentAsrFinishGrace.delete(k);
  }
  pruneRateWindows(now);
}, 60_000).unref();

function createMailerTransportConfig(env = process.env) {
  const host = String(env.SMTP_HOST || "").trim();
  const port = Number(env.SMTP_PORT || 465);
  const user = String(env.SMTP_USER || "").trim();
  const pass = String(env.SMTP_PASS || "").trim();
  if (!host || !user || !pass) return null;
  return {
    host,
    port,
    secure: port === 465,
    // Force IPv4 so hosts without public IPv6 routing never stall on unreachable AAAA records (e.g. smtp.gmail.com)
    family: 4,
    pool: true,
    maxConnections: 3,
    maxMessages: 100,
    connectionTimeout: 8000,
    greetingTimeout: 8000,
    socketTimeout: 12000,
    auth: { user, pass },
  };
}

function buildMailer() {
  const cfg = createMailerTransportConfig({
    SMTP_HOST,
    SMTP_PORT,
    SMTP_USER,
    SMTP_PASS,
  });
  if (!cfg) return null;
  return nodemailer.createTransport(cfg);
}

async function createApp(customDbPath, options = {}) {
  const db = await new CloudDB(customDbPath || DB_PATH).init();
  const mailer = options.mailer !== undefined ? options.mailer : buildMailer();
  const effectiveVolcKey = String(options.volcSpeechApiKey ?? VOLC_SPEECH_API_KEY).trim();
  const effectiveDeepseekKey = String(options.deepseekApiKey ?? DEEPSEEK_API_KEY).trim();
  const effectiveDeepseekBaseUrl = String(options.deepseekBaseUrl || DEEPSEEK_BASE_URL).replace(/\/+$/, "");
  const effectiveHedgeBaseUrl = String(
    options.llmHedgeBaseUrl ?? process.env.TYPEZERO_LLM_HEDGE_BASE_URL ?? LLM_HEDGE_BASE_URL,
  ).trim().replace(/\/+$/, "");
  const effectiveHedgeApiKey = String(
    options.llmHedgeApiKey ?? process.env.TYPEZERO_LLM_HEDGE_API_KEY ?? LLM_HEDGE_API_KEY,
  ).trim();
  const effectiveHedgeModel = String(
    options.llmHedgeModel ?? process.env.TYPEZERO_LLM_HEDGE_MODEL ?? LLM_HEDGE_MODEL,
  ).trim();
  const effectiveHedgeThinkingMode = String(
    options.llmHedgeThinkingMode ?? process.env.TYPEZERO_LLM_HEDGE_THINKING_MODE ?? LLM_HEDGE_THINKING_MODE,
  ).trim().toLowerCase() || "auto";
  const hedgeCrossProviderReady = Boolean(effectiveHedgeBaseUrl && effectiveHedgeApiKey && effectiveHedgeModel);
  const effectiveUpstreamAsrWsUrl = String(options.upstreamAsrWsUrl || "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async");
  const effectiveJwtTtlSec = resolveJwtTtlSec(
    options.jwtTtlSec ?? process.env.TYPEZERO_JWT_TTL_SEC ?? JWT_TTL_SEC,
  );
  const effectiveJwtRefreshRemainingSec = resolveJwtRefreshRemainingSec(
    options.jwtRefreshRemainingSec ?? process.env.TYPEZERO_JWT_REFRESH_REMAINING_SEC,
    effectiveJwtTtlSec,
  );
  const signAppJwt = (payload, expiresInSec = effectiveJwtTtlSec) => signJwt(payload, expiresInSec);
  const nowFn = typeof options.nowFn === "function" ? options.nowFn : Date.now;
  let lastUpstreamModelsWarmAt = 0;
  const undiciCandidate = options.undiciImpl !== undefined ? options.undiciImpl : undiciModule;
  const hasCustomFetch = typeof options.fetchImpl === "function";
  const hasPairedUndici = !hasCustomFetch && undiciCandidate?.Agent && typeof undiciCandidate?.fetch === "function";
  const upstreamKeepAliveAgent = hasPairedUndici
    ? new undiciCandidate.Agent({ keepAliveTimeout: 60_000, keepAliveMaxTimeout: 120_000, connections: 16 })
    : null;
  const hedgeKeepAliveAgent = hasPairedUndici && hedgeCrossProviderReady
    ? new undiciCandidate.Agent({ keepAliveTimeout: 60_000, keepAliveMaxTimeout: 120_000, connections: 16 })
    : null;
  const upstreamFetch = hasCustomFetch ? options.fetchImpl : (hasPairedUndici ? undiciCandidate.fetch : globalThis.fetch);
  const fetchUpstream = (url, init = {}) => (
    upstreamKeepAliveAgent ? upstreamFetch(url, { ...init, dispatcher: upstreamKeepAliveAgent }) : upstreamFetch(url, init)
  );
  const fetchHedgeUpstream = (url, init = {}) => (
    hedgeKeepAliveAgent ? upstreamFetch(url, { ...init, dispatcher: hedgeKeepAliveAgent }) : fetchUpstream(url, init)
  );
  if (!String(process.env.GITHUB_TOKEN || "").trim() && !createApp._warnedMissingGithubToken) {
    createApp._warnedMissingGithubToken = true;
    console.warn("[TypeZero Cloud] 未配置 GITHUB_TOKEN，GitHub API 额度为 60 次/小时");
  }
  const app = express();
  app.set("trust proxy", 1);
  app.use(express.json({ limit: "256kb" }));

  function resolveFeishuConfig() {
    const settings = db.getSettings();
    const webhookUrl = settings.feishuWebhookUrl || FEISHU_WEBHOOK_URL;
    const secret = settings.feishuWebhookSecret || FEISHU_WEBHOOK_SECRET;
    const appBotReady = Boolean(FEISHU_APP_ID && FEISHU_APP_SECRET && FEISHU_RECEIVE_ID);
    return {
      appBotReady,
      appId: FEISHU_APP_ID,
      appSecret: FEISHU_APP_SECRET,
      receiveId: FEISHU_RECEIVE_ID,
      webhookUrl,
      secret,
      anyReady: appBotReady || Boolean(webhookUrl),
      channelLabel: appBotReady
        ? `飞书应用直推 (${feishuReceiveIdType(FEISHU_RECEIVE_ID)}:${FEISHU_RECEIVE_ID.slice(0, 6)}...)`
        : webhookUrl
          ? `Webhook (${maskWebhookUrl(webhookUrl)})`
          : "",
    };
  }

  async function sendFeishuNotification({ title, template = "orange", markdown }) {
    const cfg = resolveFeishuConfig();
    if (cfg.appBotReady) {
      return postFeishuAppBotCard({
        appId: cfg.appId,
        appSecret: cfg.appSecret,
        receiveId: cfg.receiveId,
        title,
        template,
        markdown,
      });
    }
    if (cfg.webhookUrl) {
      return postFeishuCard({
        webhookUrl: cfg.webhookUrl,
        secret: cfg.secret,
        title,
        template,
        markdown,
      });
    }
    throw new Error("飞书提醒通道尚未配置（请配置飞书应用或 Webhook）");
  }

  function buildFeishuAdminUrl() {
    return ADMIN_TOKEN
      ? `${PUBLIC_BASE_URL}/admin/#key=${encodeURIComponent(ADMIN_TOKEN)}`
      : `${PUBLIC_BASE_URL}/admin/`;
  }

  async function notifyFeishuVoucherExhausted(voucherRow) {
    const v = formatVoucherPublic(voucherRow);
    const cfg = resolveFeishuConfig();
    const title = `⏰ 言说输入法（DictaZero）豆包语音兑换码时长已用完`;
    const markdown = [
      `**兑换码**：\`${v.code}\``,
      `**备注/朋友**：${v.note || "未填写"}`,
      `**已用 / 总额度**：${v.usedMinutes} 分钟 / ${v.quotaMinutes} 分钟（共 ${v.sessionCount} 次听写）`,
      `**状态**：已自动停止该兑换码的豆包语音中转，客户端已同步提醒用户。`,
      `[免密打开管理后台一键续期](${buildFeishuAdminUrl()})`,
    ].join("\n");

    if (typeof options.onFeishuNotify === "function") {
      await options.onFeishuNotify({ webhookUrl: cfg.webhookUrl, title, markdown, voucher: v });
      return;
    }
    if (!cfg.anyReady) return;
    try {
      await sendFeishuNotification({ title, template: "orange", markdown });
    } catch (err) {
      console.error("[TypeZero Cloud] Feishu notify failed:", err.message);
    }
  }

  async function notifyFeishuBudgetAlert(alert) {
    const cfg = resolveFeishuConfig();
    const b = alert.snapshot;
    const isTotal = alert.kind.startsWith("total_");
    const is100 = alert.kind.endsWith("_100");
    const title = is100
      ? `🚨 言说输入法（DictaZero）${isTotal ? "总预算" : "今日预算"}已触达 100% 熔断`
      : `⚠️ 言说输入法（DictaZero）${isTotal ? "总预算" : "今日预算"}已消耗达 80%`;
    const markdown = [
      `**今日消耗**：¥${(b.todaySpentMicroCny / MICRO_PER_CNY).toFixed(3)} / ¥${(b.dailyBudgetMicroCny / MICRO_PER_CNY).toFixed(2)}`,
      `**累计总消耗**：¥${(b.totalSpentMicroCny / MICRO_PER_CNY).toFixed(3)} / ¥${(b.totalBudgetMicroCny / MICRO_PER_CNY).toFixed(2)}`,
      `**当前状态**：${is100 ? "已自动触发熔断保护，避免超支" : "仍在正常运行，请提前留意水位"}`,
      `[免密打开管理后台调整预算](${buildFeishuAdminUrl()})`,
    ].join("\n");

    if (typeof options.onFeishuNotify === "function") {
      await options.onFeishuNotify({ webhookUrl: cfg.webhookUrl, title, markdown, alertKind: alert.kind });
      return;
    }
    if (!cfg.anyReady) return;
    try {
      await sendFeishuNotification({ title, template: is100 ? "red" : "orange", markdown });
    } catch (err) {
      console.error("[TypeZero Cloud] Feishu budget alert failed:", err.message);
    }
  }

  function checkAndDispatchBudgetAlerts() {
    const alerts = db.consumePendingBudgetAlerts();
    for (const a of alerts) {
      void notifyFeishuBudgetAlert(a);
    }
  }

  // Serve Admin Console static page
  app.use("/admin", express.static(path.join(__dirname, "public")));
  app.get("/admin", (_req, res) => {
    res.sendFile(path.join(__dirname, "public", "admin.html"));
  });

  // ---------- 1. Health & Public Capabilities ----------
  app.get("/api/health", (_req, res) => {
    const budget = db.getBudgetSnapshot();
    res.json({
      ok: true,
      service: "typezero-cloud",
      version: "1.1.0",
      googleOAuthEnabled: Boolean(GOOGLE_CLIENT_ID && GOOGLE_CLIENT_SECRET),
      smtpEnabled: Boolean(mailer),
      volcAsrReady: Boolean(effectiveVolcKey),
      deepseekReady: Boolean(effectiveDeepseekKey),
      cloudEngineReady: Boolean(effectiveVolcKey) && Boolean(effectiveDeepseekKey),
      hedgeCrossProviderReady,
      hedgeModel: hedgeCrossProviderReady ? effectiveHedgeModel : null,
      trialSignupEnabled: budget.trialSignupEnabled && budget.withinBudget,
      trialBonusCny: Number((budget.trialBonusMicroCny / MICRO_PER_CNY).toFixed(2)),
      trialDurationDays: budget.trialDurationDays,
      trialAsrMinutes: Math.round(budget.trialAsrQuotaSec / 60),
      trialLlmCount: budget.trialLlmQuotaCount,
    });
  });

  app.get("/api/version", async (req, res) => {
    const forceRefresh = String(req.query.refresh || "") === "1";
    const waitSync = String(req.query.sync || "") === "1";
    try {
      const manifest = typeof options.getVersionManifest === "function"
        ? await options.getVersionManifest()
        : await getLatestReleaseManifest(db, {
            forceRefresh,
            waitSync,
            minForceRefreshIntervalMs: options.versionForceRefreshMinIntervalMs ?? VERSION_FORCE_REFRESH_MIN_INTERVAL_MS,
            minEmptyShaRefreshIntervalMs: options.versionEmptyShaRefreshMinIntervalMs ?? VERSION_EMPTY_SHA_REFRESH_MIN_INTERVAL_MS,
            githubApiBaseUrl: options.githubApiBaseUrl || "https://api.github.com",
            nowFn,
            fetchTimeoutMs: options.githubFetchTimeoutMs ?? 4500,
          });
      res.setHeader("Cache-Control", "public, max-age=120");
      res.json(manifest);
    } catch (err) {
      res.status(502).json({ ok: false, error: `版本信息拉取失败：${err.message}` });
    }
  });

  // ---------- 2. Email OTP Login / Register (Gmail + Any Email) ----------
  app.post("/api/auth/email/send-code", async (req, res) => {
    const email = String(req.body?.email || "").trim().toLowerCase();
    const ip = getClientIp(req);

    if (!isValidEmail(email)) {
      return res.status(400).json({ error: "请输入有效的邮箱地址（如 Gmail / QQ / 163 / Outlook）" });
    }
    if (isDisposableEmail(email)) {
      return res.status(403).json({ error: "暂不支持一次性临时邮箱，请使用常用邮箱（推荐 Gmail）" });
    }
    if (!checkRateLimit(`otp_ip:${ip}`, 12, 3600_000)) {
      return res.status(429).json({ error: "当前网络请求过于频繁，请稍后再试" });
    }
    // Check mail transport availability BEFORE consuming per-email cooldown or inserting unused OTP rows!
    if (!mailer) {
      return res.status(503).json({
        error: "服务器邮件发信服务尚未配置（请管理员在 ECS 配置 SMTP 或 Google OAuth）",
      });
    }
    if (!checkRateLimit(`otp_email:${email}`, 1, 55_000)) {
      return res.status(429).json({ error: "验证码已发送，请 60 秒后再重试" });
    }

    const code = String(crypto.randomInt(100000, 999999));
    const now = Date.now();
    const expiresAt = now + 10 * 60 * 1000;
    db.exec(
      "INSERT INTO email_otps (email, code_hash, ip, expires_at, used, created_at) VALUES (?, ?, ?, ?, 0, ?)",
      [email, hashOtp(email, code), ip, expiresAt, now],
    );

    const mailPayload = {
      from: SMTP_FROM,
      to: email,
      subject: `言说输入法（DictaZero）登录验证码：${code}`,
      text: `您的言说输入法（DictaZero）登录验证码为：${code}（10 分钟内有效）。如非本人操作请忽略。`,
      html: `
          <div style="font-family: -apple-system, 'Segoe UI', sans-serif; max-width: 460px; margin: 0 auto; padding: 28px; background: #F6F5F0; border-radius: 14px; color: #17161B;">
            <h2 style="margin: 0 0 8px; font-size: 20px;">言说输入法（DictaZero）登录验证码</h2>
            <p style="margin: 0 0 18px; color: #66646D; font-size: 14px;">欢迎使用言说输入法（DictaZero）！新用户首次登录即可免费领取 1 个月言说自研云端引擎体验（30 天 · 300 分钟语音 + 1,500 次智能成文）。</p>
            <div style="background: #FDFCF9; border: 1px solid rgba(23,22,27,0.1); border-radius: 10px; padding: 18px; text-align: center; font-size: 32px; font-weight: 700; letter-spacing: 8px; color: #5A46E8; font-family: monospace;">
              ${code}
            </div>
            <p style="margin: 16px 0 0; color: #908D97; font-size: 12px;">验证码 10 分钟内有效，请勿转发给他人。</p>
          </div>
        `,
    };

    const isTransientSmtpError = (err) => {
      const codeName = String(err?.code || "").toUpperCase();
      if (codeName === "EAUTH" || codeName === "EENVELOPE" || codeName === "EMESSAGE") {
        return false;
      }
      const respCode = Number(err?.responseCode || 0);
      if (respCode >= 500 && respCode < 600) {
        return false;
      }
      return true;
    };

    try {
      try {
        await mailer.sendMail(mailPayload);
      } catch (firstErr) {
        if (!isTransientSmtpError(firstErr)) {
          throw firstErr;
        }
        await new Promise((resolve) => setTimeout(resolve, 250));
        await mailer.sendMail(mailPayload);
      }
      res.json({ ok: true, message: "验证码已发送至您的邮箱，请查收（如未收到请检查垃圾邮件箱）" });
    } catch (err) {
      // Roll back per-email cooldown & invalidate undelivered OTP so user can retry immediately without hitting 429
      releaseRateLimit(`otp_email:${email}`);
      db.exec("UPDATE email_otps SET used = 1 WHERE email = ? AND created_at = ?", [email, now]);
      const errCode = String(err?.code || err?.name || "MAIL_ERROR");
      console.error(`[mail] send-code failed (${errCode}): ${String(err?.message || err)}`);
      res.status(502).json({ error: `发送验证码邮件失败（${errCode}），请稍后重试或改用 Google 登录` });
    }
  });

  app.post("/api/auth/email/verify", (req, res) => {
    const email = String(req.body?.email || "").trim().toLowerCase();
    const code = String(req.body?.code || "").trim();
    const deviceId = String(req.body?.deviceId || "").trim();
    const platform = String(req.body?.platform || "").trim();
    const ip = getClientIp(req);

    if (!isValidEmail(email) || !/^\d{6}$/.test(code)) {
      return res.status(400).json({ error: "请输入有效的邮箱与 6 位数字验证码" });
    }
    if (!checkRateLimit(`verify_ip:${ip}`, 20, 600_000) || !checkRateLimit(`verify_email:${email}`, 10, 600_000)) {
      return res.status(429).json({ error: "尝试次数过多，请稍后再试" });
    }

    const row = db.queryOne(
      "SELECT * FROM email_otps WHERE email = ? AND used = 0 ORDER BY id DESC LIMIT 1",
      [email],
    );
    if (!row || row.expires_at < Date.now()) {
      return res.status(401).json({ error: "验证码无效或已过期，请重新获取" });
    }
    if (row.code_hash !== hashOtp(email, code)) {
      const nextAttempts = Number(row.attempts || 0) + 1;
      const exhausted = nextAttempts >= 5 ? 1 : 0;
      db.exec("UPDATE email_otps SET attempts = ?, used = ? WHERE id = ?", [nextAttempts, exhausted, row.id]);
      db.flushSync();
      return res.status(401).json({
        error: exhausted ? "验证码连续错误次数过多已失效，请重新获取" : "验证码无效或已过期，请重新获取",
      });
    }

    db.exec("UPDATE email_otps SET used = 1 WHERE id = ?", [row.id]);

    let { user, isNew, grantedTrial } = db.upsertUserAndMaybeGrantTrial({
      id: crypto.randomUUID(),
      email,
      deviceId,
      platform,
      ip,
    });
    if (user.is_banned) {
      return res.status(403).json({ error: "该账号已被暂停使用" });
    }

    // If binding from an existing device guest session, merge any redeemed permanent quota seamlessly
    const authHeader = String(req.headers.authorization || "");
    const rawGuestToken =
      (authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "") ||
      String(req.body?.guestToken || "").trim();
    if (rawGuestToken) {
      const guestClaims = verifyJwt(rawGuestToken);
      if (guestClaims?.uid && guestClaims.uid !== user.id) {
        const merged = db.mergeGuestIntoUser({ guestUserId: guestClaims.uid, targetUserId: user.id });
        if (merged) user = merged;
      }
    }

    const redemptions = db.listUserVipRedemptions(user.id, 10).map(formatVipRedeemPublic);
    const latestApplication = !CloudDB.isGuestEmail(user.email)
      ? db.findLatestVipCodeApplicationForUser({ userEmail: user.email })
      : null;
    const token = signAppJwt({ uid: user.id, email: user.email });
    res.json({
      ok: true,
      token,
      isNew,
      grantedTrial,
      user: formatUserPublic(user, redemptions, latestApplication),
    });
  });

  // ---------- 3. Google OAuth 2.0 One-Click Login (Desktop Browser Flow) ----------
  app.post("/api/auth/google/start", (req, res) => {
    if (!GOOGLE_CLIENT_ID || !GOOGLE_CLIENT_SECRET) {
      return res.status(503).json({ error: "Google 一键登录尚未配置（请使用下方邮箱验证码登录）" });
    }
    const deviceId = String(req.body?.deviceId || "").trim();
    const platform = String(req.body?.platform || "").trim();
    const sessionId = crypto.randomBytes(20).toString("hex");
    googleSessions.set(sessionId, {
      status: "pending",
      deviceId,
      platform,
      token: null,
      user: null,
      grantedTrial: false,
      expiresAt: Date.now() + 5 * 60 * 1000,
    });

    const redirectUri = `${PUBLIC_BASE_URL}/api/auth/google/callback`;
    const params = new URLSearchParams({
      client_id: GOOGLE_CLIENT_ID,
      redirect_uri: redirectUri,
      response_type: "code",
      scope: "openid email profile",
      state: sessionId,
      prompt: "select_account",
    });
    res.json({
      ok: true,
      sessionId,
      authUrl: `https://accounts.google.com/o/oauth2/v2/auth?${params.toString()}`,
    });
  });

  app.get("/api/auth/google/callback", async (req, res) => {
    const code = String(req.query.code || "");
    const state = String(req.query.state || "");
    const sess = googleSessions.get(state);
    if (!code || !sess || sess.expiresAt < Date.now()) {
      return res.status(400).send("登录会话已过期，请返回言说输入法（DictaZero）客户端重新点击 Google 登录。");
    }

    try {
      const redirectUri = `${PUBLIC_BASE_URL}/api/auth/google/callback`;
      const tokenResp = await fetchWithTimeout("https://oauth2.googleapis.com/token", {
        method: "POST",
        headers: { "Content-Type": "application/x-www-form-urlencoded" },
        body: new URLSearchParams({
          code,
          client_id: GOOGLE_CLIENT_ID,
          client_secret: GOOGLE_CLIENT_SECRET,
          redirect_uri: redirectUri,
          grant_type: "authorization_code",
        }),
      }, 10_000);
      const tokenJson = await tokenResp.json();
      if (!tokenResp.ok || !tokenJson.access_token) {
        throw new Error(tokenJson.error_description || "Google 令牌交换失败");
      }

      const infoResp = await fetchWithTimeout("https://openidconnect.googleapis.com/v1/userinfo", {
        headers: { Authorization: `Bearer ${tokenJson.access_token}` },
      }, 10_000);
      const info = await infoResp.json();
      if (!info.email || !info.email_verified) {
        throw new Error("未获取到已验证的 Google 邮箱");
      }

      const { user, grantedTrial } = db.upsertUserAndMaybeGrantTrial({
        id: crypto.randomUUID(),
        email: info.email,
        googleSub: info.sub || null,
        deviceId: sess.deviceId,
        platform: sess.platform,
      });
      if (user.is_banned) {
        throw new Error("该账号已被暂停使用");
      }

      const token = signAppJwt({ uid: user.id, email: user.email });
      sess.status = "completed";
      sess.token = token;
      sess.user = formatUserPublic(user);
      sess.grantedTrial = grantedTrial;

      res.send(`<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>言说输入法（DictaZero）登录成功</title>
        <style>body{font-family:-apple-system,"Segoe UI",sans-serif;background:#F6F5F0;color:#17161B;display:grid;place-items:center;height:100vh;margin:0}
        .card{background:#FDFCF9;border:1px solid rgba(23,22,27,.1);border-radius:16px;padding:32px 36px;text-align:center;max-width:420px;box-shadow:0 12px 32px rgba(0,0,0,.06)}
        h1{margin:0 0 8px;font-size:22px;color:#14804A}p{margin:0;color:#66646D;font-size:14px;line-height:1.6}</style></head>
        <body><div class="card"><h1>✅ Google 登录成功</h1><p>账号 <strong>${info.email}</strong> 已连接言说输入法（DictaZero）。<br>${
          grantedTrial ? "🎁 已为您自动发放免费体验额度！" : ""
        }<br>请直接切回言说输入法客户端，可安全关闭此页面。</p></div></body></html>`);
    } catch (err) {
      sess.status = "error";
      sess.error = err.message;
      res.status(400).send(`Google 登录失败：${err.message}`);
    }
  });

  app.get("/api/auth/google/poll", (req, res) => {
    const sessionId = String(req.query.session || "");
    const sess = googleSessions.get(sessionId);
    if (!sess) return res.status(404).json({ status: "expired" });
    if (sess.status === "completed") {
      const payload = {
        status: "completed",
        token: sess.token,
        user: sess.user,
        grantedTrial: sess.grantedTrial,
      };
      googleSessions.delete(sessionId);
      return res.json(payload);
    }
    if (sess.status === "error") {
      const err = sess.error || "登录失败";
      googleSessions.delete(sessionId);
      return res.status(400).json({ status: "error", error: err });
    }
    res.json({ status: "pending" });
  });

  // ---------- Auth Middleware ----------
  function requireUser(req, res, next) {
    const auth = String(req.headers.authorization || "");
    const token = auth.startsWith("Bearer ") ? auth.slice(7).trim() : "";
    const verified = verifyJwtDetailed(token);
    if (!verified.ok || !verified.claims?.uid) {
      const authCode = verified.reason === "expired" ? "auth_expired" : "auth_invalid";
      return res.status(401).json({
        error: "登录凭证无效或已过期，请重新登录言说输入法账号",
        code: authCode,
      });
    }
    const user = db.findUserById(verified.claims.uid);
    if (!user) return res.status(401).json({ error: "账号不存在", code: "auth_invalid" });
    if (user.is_banned) return res.status(403).json({ error: "账号已被暂停使用" });
    req.user = user;
    req.authClaims = verified.claims;
    req.refreshedToken = null;
    const nowSec = Math.floor(Date.now() / 1000);
    const remainingSec = typeof verified.claims.exp === "number" && Number.isFinite(verified.claims.exp)
      ? verified.claims.exp - nowSec
      : 0;
    if (effectiveJwtRefreshRemainingSec > 0 && remainingSec < effectiveJwtRefreshRemainingSec) {
      const freshToken = signAppJwt({ uid: user.id, email: user.email });
      req.refreshedToken = freshToken;
      attachRefreshedTokenHeader(res, freshToken);
    }
    next();
  }

  function requireAdmin(req, res, next) {
    if (!ADMIN_TOKEN) {
      return res.status(503).json({ error: "ADMIN_TOKEN 未配置" });
    }
    const headerTok = String(req.headers["x-admin-token"] || "").trim();
    const headerBuf = Buffer.from(headerTok, "utf8");
    const adminBuf = Buffer.from(ADMIN_TOKEN, "utf8");
    if (headerBuf.length !== adminBuf.length || !crypto.timingSafeEqual(headerBuf, adminBuf)) {
      return res.status(401).json({ error: "管理员密钥无效" });
    }
    next();
  }

  // ---------- 4. Account & Balance ----------
  app.post("/api/auth/refresh", requireUser, (req, res) => {
    if (!checkRateLimit(`auth_refresh:${req.user.id}`, 60, 60_000)) {
      return res.status(429).json({ error: "刷新凭证过于频繁，请稍候再试" });
    }
    const token = req.refreshedToken || signAppJwt({ uid: req.user.id, email: req.user.email });
    const claims = verifyJwt(token);
    const expSec = claims && Number.isFinite(claims.exp)
      ? claims.exp
      : Math.floor(Date.now() / 1000) + effectiveJwtTtlSec;
    attachRefreshedTokenHeader(res, token);
    res.json({
      ok: true,
      token,
      expiresAt: new Date(expSec * 1000).toISOString(),
    });
  });

  app.get("/api/me", requireUser, (req, res) => {
    const budget = db.getBudgetSnapshot();
    const redemptions = db.listUserVipRedemptions(req.user.id, 10).map(formatVipRedeemPublic);
    const latestApplication = !CloudDB.isGuestEmail(req.user.email)
      ? db.findLatestVipCodeApplicationForUser({ userEmail: req.user.email })
      : null;
    res.json({
      ok: true,
      user: formatUserPublic(req.user, redemptions, latestApplication),
      cloudAvailable: budget.withinBudget && Boolean(effectiveVolcKey) && Boolean(effectiveDeepseekKey),
    });
  });

  // ---------- 4a. Official VIP Redeem Code Top-Up (Guest or Authenticated) ----------
  app.post("/api/vip/redeem", (req, res) => {
    const ip = getClientIp(req);
    if (!checkRateLimit(`vip_redeem:${ip}`, 20, 600_000)) {
      return res.status(429).json({ error: "兑换尝试过于频繁，请稍后再试" });
    }

    const rawCode = String(req.body?.code || "").trim();
    const cleanCode = CloudDB.normalizeVoucherCode(rawCode);
    if (!cleanCode) {
      return res.status(400).json({ error: "请输入兑换码" });
    }
    if (isVoucherCodeFormat(cleanCode)) {
      return res.status(400).json({
        error: "这是旧版豆包语音单引擎兑换码（TZ- 开头），请在「自定义引擎 → 豆包语音 2.0」中使用；官方自研通用兑换码为 TZV- 开头",
      });
    }
    if (!isVipRedeemCodeFormat(cleanCode)) {
      return res.status(400).json({ error: "兑换码格式无效（应类似 TZV-XXXX-XXXX）" });
    }

    let targetUser = null;
    const auth = String(req.headers.authorization || "");
    if (auth.startsWith("Bearer ")) {
      const claims = verifyJwt(auth.slice(7).trim());
      if (claims?.uid) {
        targetUser = db.findUserById(claims.uid);
      }
    }

    if (!targetUser) {
      const deviceId = String(req.body?.deviceId || "").trim();
      const platform = String(req.body?.platform || "macos").trim();
      targetUser = db.findOrCreateGuestUser({ deviceId, platform });
    }

    const result = db.redeemVipCode({ code: cleanCode, userId: targetUser.id });
    if (!result.ok) {
      return res.status(result.status || 400).json({ error: result.error });
    }

    const token = signAppJwt({ uid: result.user.id, email: result.user.email });
    const redemptions = db.listUserVipRedemptions(result.user.id, 10).map(formatVipRedeemPublic);
    const redeemed = formatVipRedeemPublic(result.codeRow);
    const userPub = formatUserPublic(result.user, redemptions);
    res.json({
      ok: true,
      token,
      user: userPub,
      redeemed,
      message: "兑换成功！官方自研大模型已激活（未用完自然延续不过期，用完后可再次申请补充）",
    });
  });

  // ---------- 4b. Apply for Official VIP Redeem Code (User Survey -> DB + Feishu) ----------
  // ---------- 4a-2. Direct Official AI Quota Application (Registered Users Only -> Author Approval -> Direct Credit) ----------
  app.post("/api/vip/apply", async (req, res) => {
    const ip = getClientIp(req);
    if (!checkRateLimit(`vip_apply:${ip}`, 12, 3600_000)) {
      return res.status(429).json({ error: "申请提交过于频繁，请稍后再试" });
    }

    let applicantUser = null;
    const auth = String(req.headers.authorization || "");
    if (auth.startsWith("Bearer ")) {
      const claims = verifyJwt(auth.slice(7).trim());
      if (claims?.uid) {
        const u = db.findUserById(claims.uid);
        if (u && !u.is_banned) {
          applicantUser = u;
        }
      }
    }

    // Strict Registered-Users-Only Policy: quota applications require a signed-in registered account.
    if (!applicantUser || CloudDB.isGuestEmail(applicantUser.email)) {
      return res.status(401).json({
        error: "请先注册并登录账号后再申请免费自研大模型额度（仅面向已注册用户发放配额）。",
      });
    }

    const useCase = String(req.body?.useCase || "").trim();
    const occupation = String(req.body?.occupation || "").trim();
    const reason = String(req.body?.reason || "").trim();
    const deviceId = String(req.body?.deviceId || "").trim();

    if (!useCase) {
      return res.status(400).json({ error: "请填写您的主要使用场景" });
    }
    if (!occupation) {
      return res.status(400).json({ error: "请填写您的职业" });
    }
    if (!reason) {
      return res.status(400).json({ error: "请填写申请理由" });
    }

    const userEmail = applicantUser.email;
    const applicantTrial = evaluateUserTrial(applicantUser);
    const hasUsableQuota = Boolean(applicantTrial.canUseAsr || applicantTrial.canUseLlm);
    const isNearLimitTopup = Boolean(
      hasUsableQuota &&
      Number.isFinite(applicantTrial.remainingPercent) &&
      applicantTrial.remainingPercent <= 10
    );
    const isExhaustedTopup = Boolean(
      applicantTrial.status === "exhausted" || applicantTrial.status === "expired" || isNearLimitTopup
    );

    // 1) If user STILL has > 10% remaining quota (used < 90%) -> naturally carries over; allow early top-up once used >= 90%
    if (hasUsableQuota && !isNearLimitTopup) {
      return res.status(429).json({
        error: "您当前配额尚有剩余（长期有效、自然延续，无需重复申请），等已用超过 90% 或用完后再来申请补充即可。",
      });
    }

    // 2) Block duplicate submission ONLY while an existing pending application is awaiting review.
    //    If a previous application was rejected or already approved, the user can immediately submit a new one.
    const pendingApp = db.findPendingVipCodeApplicationForUser({ userEmail });
    if (pendingApp) {
      return res.status(429).json({
        error: "您已提交过配额申请，正在等待作者审核反馈，无需重复提交。",
        lastAppliedAt: pendingApp.created_at,
        application: formatVipApplicationPublic(pendingApp),
      });
    }

    const row = db.createVipCodeApplication({
      deviceId,
      userEmail,
      contact: userEmail,
      occupation,
      useCase,
      reason,
      kind: isExhaustedTopup ? "topup" : "monthly",
    });

    // Fire-and-forget Feishu notification to author (direct admin approval, zero email codes)
    const redemptions = db.listUserVipRedemptions(applicantUser.id, 1);
    const lastRedeemMs = redemptions[0]?.redeemed_at ? Date.parse(redemptions[0].redeemed_at) : 0;
    const daysSinceLastRedeem = Number.isFinite(lastRedeemMs) && lastRedeemMs > 0
      ? Math.max(1, Math.round((Date.now() - lastRedeemMs) / 86400_000))
      : null;
    const speedTag = isExhaustedTopup && daysSinceLastRedeem !== null && daysSinceLastRedeem <= 30
      ? `（⚡ ${daysSinceLastRedeem} 天内用完）`
      : "";
    const usageNote = `累计语音 ${applicantTrial.asrUsedMinutes} 分钟 · 润色 ${applicantTrial.llmUsedCount} 次 · 累计成本 ¥${(Number(applicantUser.total_used_micro_cny || 0) / MICRO_PER_CNY).toFixed(2)}`;
    const markdown = [
      `**注册账号**：${userEmail}`,
      `**类型**：${isExhaustedTopup ? (isNearLimitTopup ? `🔥 额度已用超 90% · 提前申请补充配额${speedTag}` : `🔥 额度已用完 · 申请补充配额${speedTag}`) : "✨ 首次申请免费自研大模型配额"}`,
      `**当前用量**：${usageNote}`,
      `**职业**：${occupation}`,
      `**使用场景**：${useCase}`,
      `**申请理由**：${reason}`,
      `[👉 进入后台审批（通过直接发放配额 / 填写不通过理由）](${buildFeishuAdminUrl()})`,
    ].join("\n");

    const feishuTitle = isExhaustedTopup
      ? (isNearLimitTopup ? `🔥 额度已用超 90%·申请补充配额${speedTag}` : `🔥 额度已用完·申请补充配额${speedTag}`)
      : "📩 收到新的自研大模型配额申请";
    if (typeof options.onFeishuNotify === "function") {
      Promise.resolve(options.onFeishuNotify({ title: feishuTitle, markdown, application: row })).catch(() => {});
    } else if (resolveFeishuConfig().anyReady) {
      sendFeishuNotification({
        title: feishuTitle,
        template: isExhaustedTopup ? "orange" : "blue",
        markdown,
      }).catch(() => {});
    }

    res.json({
      ok: true,
      kind: row.kind,
      application: formatVipApplicationPublic(row),
      message: isExhaustedTopup
        ? "补充配额申请已发送给作者，请等待审核反馈；通过后配额将直接生效。"
        : "申请已发送给作者，请等待审核反馈；通过后配额将直接生效。",
    });
  });

  // ---------- 4b. Doubao ASR Voucher Status (Public, Token-Gated) ----------
  app.get("/api/voucher/status", (req, res) => {
    const ip = getClientIp(req);
    if (!checkRateLimit(`voucher_status:${ip}`, 90, 60_000)) {
      return res.status(429).json({ error: "查询过于频繁，请稍后再试" });
    }
    const auth = String(req.headers.authorization || "");
    const headerCode = String(req.headers["x-voucher-code"] || "");
    const rawCode =
      (auth.startsWith("Bearer ") ? auth.slice(7).trim() : "") ||
      headerCode.trim() ||
      String(req.query.code || "").trim();
    const cleanCode = CloudDB.normalizeVoucherCode(rawCode);
    if (!isVoucherCodeFormat(cleanCode)) {
      return res.status(400).json({ error: "兑换码格式无效（应类似 TZ-XXXX-XXXX）" });
    }
    const row = db.findVoucherByCode(cleanCode);
    if (!row) {
      return res.status(404).json({ error: "兑换码不存在，请核对是否粘贴完整" });
    }
    const activatedRow = db.markVoucherActivated(row.code) || row;
    res.json({
      ok: true,
      asrReady: Boolean(effectiveVolcKey),
      voucher: formatVoucherPublic(activatedRow),
    });
  });

  // ---------- 5. LLM Polishing SSE Relay (TypeZero Cloud Engine — Desensitized) ----------
  app.get("/api/llm/v1/models", requireUser, (_req, res) => {
    res.json({ object: "list", data: [{ id: "typezero-engine", object: "model" }] });
    if (effectiveDeepseekKey && effectiveDeepseekBaseUrl) {
      const now = nowFn();
      const throttleMs = Math.max(0, Number(options.modelsWarmThrottleMs ?? 20_000));
      if (lastUpstreamModelsWarmAt === 0 || now < lastUpstreamModelsWarmAt || now - lastUpstreamModelsWarmAt >= throttleMs) {
        lastUpstreamModelsWarmAt = now;
        const warmOrigin = (fetcher, baseUrl, apiKey) => {
          const warmAc = new AbortController();
          const warmTimer = setTimeout(() => warmAc.abort(), 2500);
          fetcher(`${baseUrl}/models`, {
            method: "GET",
            headers: { Authorization: `Bearer ${apiKey}` },
            signal: warmAc.signal,
          })
            .then((r) => r?.body?.cancel?.())
            .catch(() => {})
            .finally(() => clearTimeout(warmTimer));
        };
        warmOrigin(fetchUpstream, effectiveDeepseekBaseUrl, effectiveDeepseekKey);
        if (hedgeCrossProviderReady) {
          warmOrigin(fetchHedgeUpstream, effectiveHedgeBaseUrl, effectiveHedgeApiKey);
        }
      }
    }
  });

  app.post("/api/llm/v1/chat/completions", requireUser, async (req, res) => {
    const budget = db.getBudgetSnapshot();
    if (!budget.withinBudget) {
      return res.status(503).json({
        error: {
          code: "GLOBAL_BUDGET_CAP",
          message: "言说自研云端引擎今日配额已达上限，请在「设置 → 语音与引擎」切换为自定义引擎继续无限使用",
        },
      });
    }

    const trial = evaluateUserTrial(req.user);
    const graceExp = recentAsrFinishGrace.get(req.user.id) || 0;
    const hasGracePass = graceExp > Date.now() && !req.user.is_banned;

    if (!trial.canUseLlm && !hasGracePass) {
      const isExpired = trial.status === "expired";
      return res.status(402).json({
        error: {
          code: isExpired ? "TRIAL_EXPIRED" : "TRIAL_EXHAUSTED",
          message: isExpired
            ? "你的言说自研体验已到期，输入兑换码即可续充永久额度，或切换自定义引擎"
            : "你的言说自研额度已用完，输入新兑换码即可继续充值，或切换自定义引擎",
        },
      });
    }
    if (!trial.canUseLlm && hasGracePass) {
      // Consume one-shot grace finish so final sentence completes cleanly without abrupt 402
      recentAsrFinishGrace.delete(req.user.id);
      res.setHeader("X-TypeZero-Trial-Status", trial.status);
    }

    if (!checkRateLimit(`llm_u:${req.user.id}`, 18, 60_000)) {
      return res.status(429).json({ error: { code: "RATE_LIMITED", message: "请求过于频繁，请稍候再试" } });
    }

    const curConc = activeLlmConcurrency.get(req.user.id) || 0;
    if (curConc >= 2) {
      return res.status(429).json({ error: { code: "CONCURRENCY_LIMIT", message: "并发请求过多，请稍候再试" } });
    }
    activeLlmConcurrency.set(req.user.id, curConc + 1);

    try {
      const messages = Array.isArray(req.body?.messages) ? req.body.messages : [];
      const totalChars = messages.reduce((acc, m) => acc + String(m?.content || "").length, 0);
      if (messages.length === 0 || messages.length > 4 || totalChars > 14_000) {
        return res.status(400).json({ error: { code: "INVALID_SCOPE", message: "仅限言说输入法语音成文场景使用" } });
      }
      // Purpose lock: ensure user message contains TypeZero speech/rewrite tags
      const userText = messages.map((m) => String(m?.content || "")).join("\n");
      const isTypeZeroPrompt =
        userText.includes("<raw_speech>") ||
        userText.includes("<voice_instruction>") ||
        userText.includes("个人词库");
      if (!isTypeZeroPrompt) {
        return res.status(403).json({
          error: { code: "PURPOSE_LOCKED", message: "言说自研云端引擎仅限语音成文调用，不支持通用对话" },
        });
      }
      if (!effectiveDeepseekKey) {
        return res.status(503).json({ error: { code: "ENGINE_UNAVAILABLE", message: "言说自研云端成文引擎暂不可用，请稍后重试或切换自定义引擎" } });
      }

      const wantStream = req.body?.stream !== false;
      const maxTokens = Math.min(Math.max(64, Number(req.body?.max_tokens || 600)), 4096);
      const primaryTarget = {
        role: "primary",
        baseUrl: effectiveDeepseekBaseUrl,
        apiKey: effectiveDeepseekKey,
        model: PRIMARY_LLM_MODEL,
        thinkingMode: "deepseek",
        fetcher: fetchUpstream,
      };
      const hedgeTarget = hedgeCrossProviderReady
        ? {
            role: "hedge",
            baseUrl: effectiveHedgeBaseUrl,
            apiKey: effectiveHedgeApiKey,
            model: effectiveHedgeModel,
            thinkingMode: resolveHedgeThinkingMode(
              effectiveHedgeThinkingMode,
              effectiveHedgeBaseUrl,
              effectiveHedgeModel,
            ),
            fetcher: fetchHedgeUpstream,
          }
        : {
            ...primaryTarget,
            role: "hedge",
          };
      const hedgeMode = hedgeCrossProviderReady ? "cross" : "same";

      const computeLlmCostMicroCny = (promptTokens, completionTokens) =>
        Math.max(
          LLM_MIN_MICRO_CNY_PER_REQ,
          Math.round(Math.max(0, promptTokens) * 0.025 + Math.max(0, completionTokens) * 0.25),
        );

      const upstreamConnectTimeoutMs = Math.max(50, Number(options.llmConnectTimeoutMs || 45_000));
      const streamIdleTimeoutMs = Math.max(50, Number(options.llmStreamIdleTimeoutMs || 25_000));
      const streamMaxTotalMs = Math.max(100, Number(options.llmMaxStreamDurationMs || 90_000));
      const openUpstream = (target, signal) => target.fetcher(`${target.baseUrl}/chat/completions`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${target.apiKey}`,
          ...(wantStream ? { Accept: "text/event-stream" } : {}),
        },
        body: JSON.stringify(buildLlmUpstreamPayload({
          model: target.model,
          thinkingMode: target.thinkingMode,
          wantStream,
          maxTokens,
          messages,
        })),
        signal,
      });

      if (!wantStream) {
        const ac = new AbortController();
        let clientGone = false;
        const onGone = () => { if (!res.writableEnded) { clientGone = true; ac.abort(); } };
        res.on("close", onGone);
        const t = setTimeout(() => ac.abort(), upstreamConnectTimeoutMs);
        let upstreamResp;
        try {
          upstreamResp = await openUpstream(primaryTarget, ac.signal);
        } finally {
          clearTimeout(t);
          res.off("close", onGone);
        }
        if (clientGone) return;
        if (!upstreamResp.ok) {
          await upstreamResp.body?.cancel?.().catch(() => {});
          return res.status(502).json({ error: { code: "UPSTREAM_ERROR", message: "言说自研云端成文引擎响应异常，请稍候重试" } });
        }
        const json = await upstreamResp.json();
        const promptToks = Number(json?.usage?.prompt_tokens ?? Math.ceil(totalChars * 0.7));
        const compToks = Number(json?.usage?.completion_tokens ?? 120);
        db.deductUsage({
          userId: req.user.id,
          email: req.user.email,
          service: "llm",
          model: primaryTarget.model,
          units: promptToks + compToks,
          costMicroCny: computeLlmCostMicroCny(promptToks, compToks),
        });
        checkAndDispatchBudgetAlerts();
        if (json && typeof json === "object") json.model = "typezero-engine";
        return res.json(json);
      }

      const envHedgeMs = Number(process.env.TYPEZERO_LLM_HEDGE_MS);
      const hedgeDelayMs = options.llmHedgeDelayMs !== undefined
        ? Number(options.llmHedgeDelayMs)
        : (Number.isFinite(envHedgeMs) ? envHedgeMs : 750);
      const reqStartMs = Date.now();
      let clientGone = false;
      let winner = null;
      let hedgeTriggered = false;
      let hedgeTimer = null;
      let billedStream = false;
      let metricLogged = false;
      let raceSettled = false;
      const legs = [];
      let resolveRace;
      const raceDone = new Promise((r) => { resolveRace = r; });

      const finishRace = (ok) => {
        if (raceSettled) return;
        raceSettled = true;
        if (hedgeTimer) { clearTimeout(hedgeTimer); hedgeTimer = null; }
        resolveRace(ok);
      };
      const clearLegTimers = (leg) => {
        clearTimeout(leg.connectTimer);
        clearTimeout(leg.idleTimer);
        clearTimeout(leg.maxTotalTimer);
      };
      const emitMetric = (leg) => {
        if (metricLogged) return;
        metricLogged = true;
        const m = {
          upHdrMs: leg ? leg.hdrMs : (legs[0]?.hdrMs ?? -1),
          upFirstTokMs: leg ? leg.firstTokMs : -1,
          hedged: hedgeTriggered ? 1 : 0,
          hedgeMode,
          winner: leg ? leg.role : "none",
          hedgeModel: hedgeTarget.model,
        };
        try { options.onLlmStreamMetric?.(m); } catch {}
        console.log(
          `[TypeZero Cloud] llm_stream upHdrMs=${m.upHdrMs} upFirstTokMs=${m.upFirstTokMs} hedged=${m.hedged} hedgeMode=${m.hedgeMode} winner=${m.winner} hedgeModel=${m.hedgeModel}`,
        );
      };
      const inspectSseLine = (leg, rawLine) => {
        const trimmed = rawLine.trim();
        if (!trimmed.startsWith("data:")) return false;
        const payloadStr = trimmed.slice(5).trim();
        if (!payloadStr) return false;
        if (payloadStr === "[DONE]") return true;
        try {
          const parsed = JSON.parse(payloadStr);
          const token = parsed?.choices?.[0]?.delta?.content;
          if (parsed?.usage && typeof parsed.usage === "object") {
            if (Number.isFinite(Number(parsed.usage.prompt_tokens))) leg.usagePromptTokens = Number(parsed.usage.prompt_tokens);
            if (Number.isFinite(Number(parsed.usage.completion_tokens))) leg.usageCompletionTokens = Number(parsed.usage.completion_tokens);
            if (Number.isFinite(Number(parsed.usage.total_tokens))) leg.usageTotalTokens = Number(parsed.usage.total_tokens);
          }
          if (typeof token === "string" && token.length > 0) {
            leg.streamedContentChars += token.length;
            return true;
          }
        } catch {}
        return false;
      };
      const deductStreamIfNeeded = (leg) => {
        if (billedStream || !leg || (leg.outputRawBytes <= 0 && leg.streamedContentChars <= 0)) return;
        if (leg.sseLineRemainder) { inspectSseLine(leg, leg.sseLineRemainder); leg.sseLineRemainder = ""; }
        billedStream = true;
        let promptToks;
        let compToks;
        if (leg.usagePromptTokens !== null && leg.usageCompletionTokens !== null) {
          promptToks = leg.usagePromptTokens;
          compToks = leg.usageCompletionTokens;
        } else if (leg.usageTotalTokens !== null) {
          promptToks = Math.min(leg.usageTotalTokens, Math.ceil(totalChars * 0.7));
          compToks = Math.max(0, leg.usageTotalTokens - promptToks);
        } else {
          promptToks = Math.ceil(totalChars * 0.7);
          const effOutChars = leg.streamedContentChars > 0 ? leg.streamedContentChars : Math.ceil(leg.outputRawBytes * 0.25);
          compToks = Math.max(1, Math.ceil(effOutChars * 0.7));
        }
        db.deductUsage({
          userId: req.user.id,
          email: req.user.email,
          service: "llm",
          model: leg.model || primaryTarget.model,
          units: promptToks + compToks,
          costMicroCny: computeLlmCostMicroCny(promptToks, compToks),
        });
        checkAndDispatchBudgetAlerts();
      };
      const claimWin = (leg) => {
        if (winner || clientGone) return false;
        winner = leg;
        leg.firstTokMs = Math.max(0, Date.now() - reqStartMs);
        if (hedgeTimer) { clearTimeout(hedgeTimer); hedgeTimer = null; }
        for (const other of legs) {
          if (other !== leg) { clearLegTimers(other); other.ac.abort(); other.reader?.cancel?.().catch(() => {}); }
        }
        res.setHeader("Content-Type", "text/event-stream; charset=utf-8");
        res.setHeader("Cache-Control", "no-cache");
        res.setHeader("X-Accel-Buffering", "no");
        for (const buf of leg.bufferedChunks) if (!res.writableEnded) res.write(buf);
        leg.bufferedChunks.length = 0;
        return true;
      };
      const launchHedge = () => {
        if (hedgeTriggered || winner || clientGone || raceSettled) return;
        if (hedgeTimer) { clearTimeout(hedgeTimer); hedgeTimer = null; }
        hedgeTriggered = true;
        runLeg("hedge", hedgeTarget).catch(() => {});
      };
      const runLeg = async (role, target) => {
        const leg = {
          role,
          model: target.model,
          ac: new AbortController(),
          reader: null,
          connectTimer: null,
          idleTimer: null,
          maxTotalTimer: null,
          hdrMs: -1,
          firstTokMs: -1,
          bufferedChunks: [],
          sseLineRemainder: "",
          streamedContentChars: 0,
          outputRawBytes: 0,
          usagePromptTokens: null,
          usageCompletionTokens: null,
          usageTotalTokens: null,
          failed: false,
        };
        legs.push(leg);
        try {
          leg.connectTimer = setTimeout(() => leg.ac.abort(), upstreamConnectTimeoutMs);
          const resp = await openUpstream(target, leg.ac.signal);
          clearTimeout(leg.connectTimer);
          leg.hdrMs = Math.max(0, Date.now() - reqStartMs);
          if (clientGone || (winner && winner !== leg)) { await resp.body?.cancel?.().catch(() => {}); return; }
          if (!resp.ok) { await resp.body?.cancel?.().catch(() => {}); leg.failed = true; return; }

          leg.reader = resp.body.getReader();
          const decoder = new TextDecoder();
          const resetIdle = () => {
            clearTimeout(leg.idleTimer);
            leg.idleTimer = setTimeout(() => { leg.ac.abort(); leg.reader?.cancel?.().catch(() => {}); }, streamIdleTimeoutMs);
          };
          leg.maxTotalTimer = setTimeout(() => { leg.ac.abort(); leg.reader?.cancel?.().catch(() => {}); }, streamMaxTotalMs);
          resetIdle();

          while (true) {
            const { done, value } = await leg.reader.read();
            if (done) break;
            if (clientGone || (winner && winner !== leg)) { leg.reader.cancel().catch(() => {}); break; }
            resetIdle();
            leg.outputRawBytes += value.byteLength || value.length || 0;
            const lines = (leg.sseLineRemainder + decoder.decode(value, { stream: true })).split("\n");
            leg.sseLineRemainder = lines.pop() ?? "";
            let hitContent = false;
            for (const ln of lines) if (inspectSseLine(leg, ln)) hitContent = true;
            if (winner === leg) {
              if (!res.writableEnded) res.write(Buffer.from(value));
            } else if (!winner) {
              leg.bufferedChunks.push(Buffer.from(value));
              if (hitContent) claimWin(leg);
            }
          }
          const tail = decoder.decode();
          if (tail) leg.sseLineRemainder += tail;
          let tailHit = false;
          if (leg.sseLineRemainder) { tailHit = inspectSseLine(leg, leg.sseLineRemainder); leg.sseLineRemainder = ""; }
          if (!winner && tailHit && !clientGone) claimWin(leg);
          if (winner !== leg && !winner && !clientGone) leg.failed = true;
        } catch {
          if (winner !== leg && !winner && !clientGone) leg.failed = true;
        } finally {
          clearLegTimers(leg);
          if (winner === leg) {
            try { deductStreamIfNeeded(leg); } catch {}
            try { emitMetric(leg); } catch {}
            try { if (!res.writableEnded) res.end(); } catch {}
            finishRace(true);
          } else if (leg.failed && !winner && !clientGone && !raceSettled) {
            if (leg.role === "primary" && !hedgeTriggered && hedgeTimer) {
              if (hedgeCrossProviderReady) {
                launchHedge();
                return;
              }
              clearTimeout(hedgeTimer);
              hedgeTimer = null;
            }
            if (!hedgeTimer && legs.every((l) => l.failed)) finishRace(false);
          }
        }
      };

      const onClientAbort = () => {
        if (!res.writableEnded) {
          clientGone = true;
          if (hedgeTimer) { clearTimeout(hedgeTimer); hedgeTimer = null; }
          if (winner) { try { deductStreamIfNeeded(winner); } catch {} try { emitMetric(winner); } catch {} }
          for (const leg of legs) { clearLegTimers(leg); leg.ac.abort(); leg.reader?.cancel?.().catch(() => {}); }
          finishRace(true);
        }
      };
      res.on("close", onClientAbort);

      try {
        if (hedgeDelayMs > 0) {
          hedgeTimer = setTimeout(() => {
            hedgeTimer = null;
            launchHedge();
          }, hedgeDelayMs);
        }
        runLeg("primary", primaryTarget).catch(() => {});
        const ok = await raceDone;
        if (!ok && !clientGone && !res.headersSent) {
          return res.status(502).json({ error: { code: "UPSTREAM_ERROR", message: "言说自研云端成文引擎响应异常，请稍候重试" } });
        }
      } finally {
        res.off("close", onClientAbort);
        if (hedgeTimer) { clearTimeout(hedgeTimer); hedgeTimer = null; }
        for (const leg of legs) clearLegTimers(leg);
      }
    } catch (err) {
      if (!res.headersSent) {
        res.status(502).json({ error: { code: "RELAY_ERROR", message: "言说自研云端连接异常，请稍候重试" } });
      } else {
        res.end();
      }
    } finally {
      const cur = activeLlmConcurrency.get(req.user.id) || 1;
      if (cur <= 1) activeLlmConcurrency.delete(req.user.id);
      else activeLlmConcurrency.set(req.user.id, cur - 1);
    }
  });

  // ---------- 5.6 Ultra-Sanitized Numeric Diagnostic Telemetry ----------
  function sanitizeDiagId(raw, maxLen = 48) {
    return String(raw || "")
      .replace(/[^A-Za-z0-9._:/+-]/g, "")
      .slice(0, maxLen);
  }

  function clampDiagInt(raw, min, max, fallback = 0) {
    const n = Number(raw);
    if (!Number.isFinite(n)) return fallback;
    return Math.max(min, Math.min(max, Math.round(n)));
  }

  function sanitizeDiagnosticEvent(raw, { receivedAt, userId, userEmail, deviceId }) {
    if (!raw || typeof raw !== "object") return null;
    const mode = sanitizeDiagId(raw.mode, 20) || "dictate";
    const gapSec = clampDiagInt(raw.gapSec, -1, 604_800, -1);
    const dialogCtxChars = clampDiagInt(raw.dialogCtxChars, 0, 50_000, 0);
    const recentCtxChars = clampDiagInt(raw.recentCtxChars, 0, 50_000, 0);
    const asrRawChars = clampDiagInt(raw.asrRawChars, 0, 50_000, 0);
    const finalChars = clampDiagInt(raw.finalChars, 0, 50_000, 0);
    const e2eMs = clampDiagInt(raw.e2eMs, 0, 600_000, 0);
    const guardHit = sanitizeDiagId(raw.guardHit, 32) || "none";
    const errorCode = sanitizeDiagId(raw.errorCode, 48);
    const landed = raw.landed === undefined ? true : Boolean(raw.landed);

    const flags = [];
    if (mode === "dictate" && asrRawChars > 0 && finalChars >= Math.max(asrRawChars * 2 + 6, asrRawChars + 12)) {
      flags.push("BLEED_SUSPECT");
    }
    if (guardHit && guardHit !== "none") {
      flags.push("GUARD_HIT");
    }
    if (gapSec > 120 && (dialogCtxChars > 0 || recentCtxChars > 0)) {
      flags.push("STALE_CTX");
    }
    if (errorCode) {
      flags.push("ERROR");
    }
    if (!landed) {
      flags.push("NOT_LANDED");
    }
    if (e2eMs >= 4500) {
      flags.push("SLOW_E2E");
    }

    return {
      receivedAt,
      eventTs: clampDiagInt(raw.ts, 0, 9_999_999_999_999, Date.now()),
      userId: sanitizeDiagId(userId, 64),
      userEmail: String(userEmail || "").trim().toLowerCase().slice(0, 120),
      deviceId: sanitizeDiagId(deviceId, 64),
      appVer: sanitizeDiagId(raw.appVer, 24),
      appBuild: sanitizeDiagId(raw.appBuild, 16),
      osVer: sanitizeDiagId(raw.osVer, 24),
      arch: sanitizeDiagId(raw.arch, 16),
      mode,
      asr: sanitizeDiagId(raw.asr, 24),
      llmProvider: sanitizeDiagId(raw.llmProvider, 24),
      model: sanitizeDiagId(raw.model, 48),
      style: sanitizeDiagId(raw.style, 20),
      hasCustomStyle: Boolean(raw.hasCustomStyle),
      liveInline: raw.liveInline === undefined ? true : Boolean(raw.liveInline),
      warmStandby: Boolean(raw.warmStandby),
      appBundle: sanitizeDiagId(raw.appBundle, 64),
      gapSec,
      sameApp: Boolean(raw.sameApp),
      dialogCtxChars,
      recentCtxChars,
      precedingChars: clampDiagInt(raw.precedingChars, 0, 50_000, 0),
      selectedChars: clampDiagInt(raw.selectedChars, 0, 50_000, 0),
      asrRawChars,
      draftChars: clampDiagInt(raw.draftChars, 0, 50_000, 0),
      emittedChars: clampDiagInt(raw.emittedChars, 0, 50_000, 0),
      boxLen: clampDiagInt(raw.boxLen, -1, 200_000, -1),
      finalChars,
      durationMs: clampDiagInt(raw.durationMs, 0, 600_000, 0),
      asrMs: clampDiagInt(raw.asrMs, 0, 600_000, 0),
      ttftMs: clampDiagInt(raw.ttftMs, 0, 600_000, 0),
      llmTotalMs: clampDiagInt(raw.llmTotalMs, 0, 600_000, 0),
      e2eMs,
      fastPath: Boolean(raw.fastPath),
      specStatus: sanitizeDiagId(raw.specStatus, 32),
      guardHit,
      finalizeBranch: sanitizeDiagId(raw.finalizeBranch, 48),
      landed,
      errorCode,
      anomalyFlags: flags.join(","),
    };
  }

  app.post("/api/telemetry/diagnostics", (req, res) => {
    const ip = getClientIp(req);
    const deviceId = sanitizeDiagId(req.body?.deviceId, 64);
    if (!deviceId) {
      return res.status(400).json({ error: "missing deviceId" });
    }
    if (!checkRateLimit(`diag:${ip}:${deviceId}`, 60, 10 * 60 * 1000)) {
      return res.status(429).json({ error: "rate limited" });
    }
    const rawEvents = Array.isArray(req.body?.events) ? req.body.events.slice(0, 30) : [];
    if (rawEvents.length === 0) {
      return res.json({ ok: true, accepted: 0 });
    }

    let userId = "";
    let userEmail = "";
    const isAnonymousReport = req.body?.anonymous === true || deviceId.startsWith("anon-");
    if (!isAnonymousReport) {
      const authHeader = String(req.headers.authorization || "");
      if (authHeader.startsWith("Bearer ")) {
        const verified = verifyJwt(authHeader.slice(7).trim(), JWT_SECRET);
        if (verified?.uid) {
          const user = db.findUserById(verified.uid);
          if (user) {
            userId = user.id;
            userEmail = user.email || "";
          }
        }
      }
      if (!userId) {
        const byDevice = db.findUserByDeviceId(deviceId);
        if (byDevice) {
          userId = byDevice.id;
          userEmail = byDevice.email || "";
        }
      }
    }

    const receivedAt = new Date().toISOString();
    const cleaned = rawEvents
      .map((item) => sanitizeDiagnosticEvent(item, { receivedAt, userId, userEmail, deviceId }))
      .filter(Boolean);

    const accepted = db.insertDiagnosticEvents(cleaned);
    res.json({ ok: true, accepted });
  });

  // ---------- 6. Admin API ----------
  app.get("/api/admin/diagnostics", requireAdmin, (req, res) => {
    const q = String(req.query?.q || "").trim();
    const anomalyOnly = req.query?.anomalyOnly === "1" || req.query?.anomalyOnly === "true";
    const limit = Number(req.query?.limit || 100);
    const result = db.queryDiagnosticEvents({ query: q, anomalyOnly, limit });
    res.json({ ok: true, ...result });
  });

  app.get("/api/admin/overview", requireAdmin, (_req, res) => {
    const budget = db.getBudgetSnapshot();
    const feishuCfg = resolveFeishuConfig();
    const userStats = db.queryOne(
      "SELECT COUNT(*) AS total_users, SUM(trial_granted) AS trial_users FROM users",
    );
    const users = db.queryAll(
      "SELECT * FROM users ORDER BY created_at DESC LIMIT 200",
    );
    const vouchers = db.listVouchers(200).map(formatVoucherPublic);
    const vipCodes = db.listVipRedeemCodes(200).map(formatVipRedeemPublic);
    const vipApplications = db.listVipCodeApplications(100);
    const recentLogs = db.queryAll(
      "SELECT * FROM usage_logs ORDER BY id DESC LIMIT 60",
    );
    res.json({
      ok: true,
      envStatus: {
        volcAsrKeyConfigured: Boolean(VOLC_SPEECH_API_KEY),
        deepseekKeyConfigured: Boolean(DEEPSEEK_API_KEY),
        smtpConfigured: Boolean(mailer),
        googleOAuthConfigured: Boolean(GOOGLE_CLIENT_ID && GOOGLE_CLIENT_SECRET),
        feishuWebhookConfigured: feishuCfg.anyReady,
      },
      feishuWebhookMasked: feishuCfg.channelLabel,
      budget: {
        ...budget,
        trialBonusCny: Number((budget.trialBonusMicroCny / MICRO_PER_CNY).toFixed(2)),
        trialAsrMinutes: Math.round(budget.trialAsrQuotaSec / 60),
        dailyBudgetCny: Number((budget.dailyBudgetMicroCny / MICRO_PER_CNY).toFixed(2)),
        totalBudgetCny: Number((budget.totalBudgetMicroCny / MICRO_PER_CNY).toFixed(2)),
        todaySpentCny: Number((budget.todaySpentMicroCny / MICRO_PER_CNY).toFixed(4)),
        totalSpentCny: Number((budget.totalSpentMicroCny / MICRO_PER_CNY).toFixed(4)),
      },
      totalUsers: Number(userStats?.total_users || 0),
      trialUsers: Number(userStats?.trial_users || 0),
      users: users.map((u) => formatUserPublic(u)),
      vouchers,
      vipCodes,
      vipApplications,
      recentLogs: recentLogs.map((l) => ({
        ...l,
        costCny: Number((l.cost_micro_cny / MICRO_PER_CNY).toFixed(5)),
      })),
    });
  });

  const handleSaveFeishuConfig = (req, res) => {
    const patch = {};
    if (typeof req.body?.webhookUrl === "string") {
      patch.feishuWebhookUrl = req.body.webhookUrl.trim();
    }
    const rawSecret = typeof req.body?.secret === "string"
      ? req.body.secret
      : (typeof req.body?.webhookSecret === "string" ? req.body.webhookSecret : null);
    if (rawSecret !== null) {
      patch.feishuWebhookSecret = rawSecret.trim();
    }
    db.updateSettings(patch);
    const cfg = resolveFeishuConfig();
    res.json({
      ok: true,
      feishuWebhookConfigured: Boolean(cfg.webhookUrl),
      feishuWebhookMasked: maskWebhookUrl(cfg.webhookUrl),
    });
  };
  app.post("/api/admin/feishu/config", requireAdmin, handleSaveFeishuConfig);
  app.post("/api/admin/feishu", requireAdmin, handleSaveFeishuConfig);

  app.post("/api/admin/feishu/test", requireAdmin, async (_req, res) => {
    const cfg = resolveFeishuConfig();
    if (!cfg.anyReady) {
      return res.status(400).json({ error: "请先配置飞书应用或自定义机器人 Webhook 地址" });
    }
    try {
      const result = await sendFeishuNotification({
        title: "✅ 言说输入法（DictaZero）飞书提醒通道已连通",
        template: "green",
        markdown: [
          "言说输入法（DictaZero）预算水位与兑换码到期提醒已成功接入飞书！",
          "当日预算/总预算达到 80%/100% 或兑换码用完时，系统会自动推送卡片通知。",
          `[免密打开管理后台](${buildFeishuAdminUrl()})`,
        ].join("\n"),
      });
      res.json({ ok: true, channel: result.channel || "webhook", message: "测试消息已成功发送到飞书！" });
    } catch (err) {
      res.status(502).json({ error: `飞书发送失败：${err.message}` });
    }
  });

  app.post("/api/admin/vouchers", requireAdmin, (req, res) => {
    const count = Math.min(50, Math.max(1, Math.round(Number(req.body?.count || 1))));
    const quotaMinutes = Number(req.body?.quotaMinutes ?? 500);
    if (!Number.isFinite(quotaMinutes) || quotaMinutes < 1 || quotaMinutes > 100_000) {
      return res.status(400).json({ error: "请输入有效的额度分钟数（1 ~ 100000 分钟）" });
    }
    const note = String(req.body?.note || "").trim();
    const created = db.createVouchers({ count, quotaMinutes, note }).map(formatVoucherPublic);
    res.json({ ok: true, vouchers: created });
  });

  app.post("/api/admin/vouchers/:code/update", requireAdmin, (req, res) => {
    const updated = db.updateVoucher(req.params.code, {
      note: req.body?.note,
      quotaMinutes: req.body?.quotaMinutes,
      addMinutes: req.body?.addMinutes,
      status: req.body?.status,
    });
    if (!updated) return res.status(404).json({ error: "兑换码不存在" });
    res.json({ ok: true, voucher: formatVoucherPublic(updated) });
  });

  app.post("/api/admin/vip-codes", requireAdmin, (req, res) => {
    const count = Math.min(50, Math.max(1, Math.round(Number(req.body?.count || 1))));
    const amountCny = Number(req.body?.amountCny ?? 5);
    if (!Number.isFinite(amountCny) || amountCny < 0.5 || amountCny > 10_000) {
      return res.status(400).json({ error: "请输入有效高值上限（0.5 ~ 10000 元）" });
    }
    const durationDays = Math.min(3650, Math.max(1, Math.round(Number(req.body?.durationDays ?? 30))));
    const asrMinutes = req.body?.asrMinutes !== undefined && req.body?.asrMinutes !== ""
      ? Number(req.body.asrMinutes)
      : 0;
    const llmCount = req.body?.llmCount !== undefined && req.body?.llmCount !== ""
      ? Number(req.body.llmCount)
      : 0;
    const note = String(req.body?.note || "").trim();
    const created = db
      .createVipRedeemCodes({ count, amountCny, durationDays, asrMinutes, llmCount, note })
      .map(formatVipRedeemPublic);
    res.json({ ok: true, vipCodes: created });
  });

  app.post("/api/admin/vip-codes/:code/update", requireAdmin, (req, res) => {
    const updated = db.updateVipRedeemCode(req.params.code, {
      note: req.body?.note,
      status: req.body?.status,
    });
    if (!updated) return res.status(404).json({ error: "官方兑换码不存在" });
    res.json({ ok: true, vipCode: formatVipRedeemPublic(updated) });
  });

  app.post("/api/admin/vip-applications/:id/approve", requireAdmin, (req, res) => {
    const appRow = db.findVipCodeApplicationById(req.params.id);
    if (!appRow) {
      return res.status(404).json({ error: "申请记录不存在" });
    }
    // Idempotency guard: if this application was already approved, return existing result without crediting twice!
    if ((appRow.status === "approved" || appRow.status === "issued") && appRow.issued_code) {
      const existingCodeRow = db.findVipRedeemCode(appRow.issued_code);
      return res.json({
        ok: true,
        idempotent: true,
        autoRedeemed: appRow.status === "approved",
        creditedAccount: existingCodeRow?.redeemed_by_email || appRow.user_email || "",
        grantedAmountCny: Number(appRow.granted_amount_cny || existingCodeRow?.amount_cny || 0),
        vipCode: existingCodeRow ? formatVipRedeemPublic(existingCodeRow) : { code: appRow.issued_code },
        application: formatVipApplicationPublic(appRow),
        message: `该申请已审核通过并直发配额（${appRow.user_email || existingCodeRow?.redeemed_by_email || ""}），未重复发放。`,
      });
    }
    if (appRow.status === "rejected") {
      return res.status(409).json({ error: "该申请已标记为不通过，请等待用户重新提交申请" });
    }

    const amountCny = Number(req.body?.amountCny ?? 5);
    if (!Number.isFinite(amountCny) || amountCny < 0.5 || amountCny > 10_000) {
      return res.status(400).json({ error: "请输入有效配额上限（0.5 ~ 10000 元）" });
    }

    // Strict Registered-Users-Only Direct Grant (no email code flow)
    let targetUser = null;
    if (appRow.user_email) {
      targetUser = db.findUserByEmail(appRow.user_email);
    }
    if (!targetUser && appRow.contact && appRow.contact.includes("@")) {
      targetUser = db.findUserByEmail(appRow.contact);
    }
    if (!targetUser || CloudDB.isGuestEmail(targetUser.email)) {
      return res.status(400).json({
        error: "该申请未关联已注册账号，仅支持直接为已注册用户发放配额（可将其标记为不通过并提示先注册）。",
      });
    }

    const reviewNote = String(req.body?.reviewNote || "").trim().slice(0, 300);
    const note = String(
      req.body?.note || `审核直发·${appRow.occupation || "用户"}·${targetUser.email}`,
    ).trim().slice(0, 80);

    const [created] = db.createVipRedeemCodes({ count: 1, amountCny, note });
    const redeemedRes = db.redeemVipCode({ code: created.code, userId: targetUser.id });
    if (!redeemedRes.ok) {
      return res.status(500).json({ error: redeemedRes.error || "配额入账失败，请重试" });
    }

    const updatedApp = db.markVipCodeApplicationIssued(appRow.id, {
      status: "approved",
      issuedCode: created.code,
      grantedAmountCny: amountCny,
      reviewNote,
    });

    res.json({
      ok: true,
      autoRedeemed: true,
      creditedAccount: targetUser.email,
      grantedAmountCny: amountCny,
      vipCode: formatVipRedeemPublic(redeemedRes.codeRow),
      application: formatVipApplicationPublic(updatedApp),
      message: `已通过审核并直接为 ${targetUser.email} 发放 ¥${amountCny.toFixed(2)} 配额，用户客户端自动生效。`,
    });
  });

  app.post("/api/admin/vip-applications/:id/reject", requireAdmin, (req, res) => {
    const appRow = db.findVipCodeApplicationById(req.params.id);
    if (!appRow) {
      return res.status(404).json({ error: "申请记录不存在" });
    }
    if (appRow.status === "approved" || appRow.status === "issued") {
      return res.status(409).json({ error: "该申请已通过并发放配额，无法改为不通过" });
    }
    const reason = String(req.body?.reason || "").trim().slice(0, 300);
    if (!reason) {
      return res.status(400).json({ error: "请填写不通过理由，该理由将直接展示给申请用户" });
    }
    const updatedApp = db.markVipCodeApplicationRejected(appRow.id, { reviewNote: reason });
    res.json({
      ok: true,
      application: formatVipApplicationPublic(updatedApp),
      message: `已标记为不通过，拒绝理由将同步反馈至 ${appRow.user_email || appRow.contact || "用户"} 的客户端。`,
    });
  });

  app.post("/api/admin/settings", requireAdmin, (req, res) => {
    const patch = {};
    if (req.body?.trialBonusCny !== undefined) {
      patch.trialBonusMicroCny = Math.max(0, Math.round(Number(req.body.trialBonusCny) * MICRO_PER_CNY));
    }
    if (req.body?.trialDurationDays !== undefined) {
      patch.trialDurationDays = Math.max(1, Math.round(Number(req.body.trialDurationDays)));
    }
    if (req.body?.trialAsrMinutes !== undefined) {
      patch.trialAsrQuotaSec = Math.max(60, Math.round(Number(req.body.trialAsrMinutes) * 60));
    }
    if (req.body?.trialLlmCount !== undefined) {
      patch.trialLlmQuotaCount = Math.max(10, Math.round(Number(req.body.trialLlmCount)));
    }
    if (req.body?.dailyBudgetCny !== undefined) {
      patch.dailyBudgetMicroCny = Math.max(0, Math.round(Number(req.body.dailyBudgetCny) * MICRO_PER_CNY));
    }
    if (req.body?.totalBudgetCny !== undefined) {
      patch.totalBudgetMicroCny = Math.max(0, Math.round(Number(req.body.totalBudgetCny) * MICRO_PER_CNY));
    }
    if (typeof req.body?.trialSignupEnabled === "boolean") {
      patch.trialSignupEnabled = req.body.trialSignupEnabled;
    }
    if (typeof req.body?.relayEnabled === "boolean") {
      patch.relayEnabled = req.body.relayEnabled;
    }
    const updated = db.updateSettings(patch);
    res.json({ ok: true, settings: updated });
  });

  app.post("/api/admin/users/:id/grant", requireAdmin, (req, res) => {
    const user = db.findUserById(req.params.id);
    if (!user) return res.status(404).json({ error: "用户不存在" });
    const addCny = Number(req.body?.amountCny || 0);
    const addDays = Number(req.body?.addDays || 0);
    const addAsrMinutes = Number(req.body?.addAsrMinutes || 0);
    const addLlmCount = Number(req.body?.addLlmCount || 0);
    if (!Number.isFinite(addCny) || (addCny === 0 && addDays === 0 && addAsrMinutes === 0 && addLlmCount === 0)) {
      return res.status(400).json({ error: "请输入有效的增减额度" });
    }
    const updated = db.grantUserExtra({
      userId: user.id,
      amountCny: addCny,
      addDays,
      addAsrMinutes,
      addLlmCount,
    });
    res.json({ ok: true, user: formatUserPublic(updated) });
  });

  app.post("/api/admin/users/:id/ban", requireAdmin, (req, res) => {
    const user = db.findUserById(req.params.id);
    if (!user) return res.status(404).json({ error: "用户不存在" });
    const rawBanned = req.body?.banned !== undefined ? req.body.banned : req.body?.ban;
    const banned = rawBanned ? 1 : 0;
    db.exec("UPDATE users SET is_banned = ? WHERE id = ?", [banned, user.id]);
    db.flushSync();
    res.json({ ok: true, user: formatUserPublic(db.findUserById(user.id)) });
  });

  // ---------- 7. Volcengine Seed-ASR 2.0 Binary WebSocket Relay ----------
  const server = http.createServer(app);
  const wss = new WebSocketServer({ noServer: true, maxPayload: 256 * 1024 });

  function rejectWsUpgrade(socket, code, reason, extraHeaders = null) {
    let response = `HTTP/1.1 ${code} ${reason}\r\nConnection: close\r\nContent-Length: 0\r\n`;
    if (extraHeaders && typeof extraHeaders === "object") {
      for (const [k, v] of Object.entries(extraHeaders)) {
        if (!k || v === undefined || v === null) continue;
        const safeKey = String(k).replace(/[\r\n:]/g, "").trim();
        const safeVal = String(v).replace(/[\r\n]/g, "").trim();
        if (safeKey && safeVal) {
          response += `${safeKey}: ${safeVal}\r\n`;
        }
      }
    }
    socket.end(`${response}\r\n`);
  }

  server.on("upgrade", (req, socket, head) => {
    const url = new URL(req.url, "http://localhost");
    if (url.pathname !== "/api/asr/ws") {
      socket.destroy();
      return;
    }

    const authHeader = String(req.headers.authorization || "");
    const headerApiKey = String(req.headers["x-api-key"] || "");
    const headerVoucher = String(req.headers["x-voucher-code"] || "");
    const rawToken =
      url.searchParams.get("token") ||
      (authHeader.startsWith("Bearer ") ? authHeader.slice(7).trim() : "") ||
      headerVoucher.trim() ||
      headerApiKey.trim();

    let sessionPrincipal = null; // { kind: 'voucher', voucher } | { kind: 'user', user }
    let concurrencyKey = "";
    let maxSessionMs = 180_000;

    if (isVoucherCodeFormat(rawToken)) {
      const voucher = db.findVoucherByCode(rawToken);
      if (!voucher) {
        rejectWsUpgrade(socket, 401, "Unauthorized", { "X-TypeZero-Auth-Error": "auth_invalid" });
        return;
      }
      if ((voucher.status || "active") !== "active") {
        rejectWsUpgrade(socket, 403, "Forbidden");
        return;
      }
      const settings = db.getSettings();
      const remSec = Number(voucher.quota_seconds || 0) - Number(voucher.used_seconds || 0);
      if (remSec <= 0 || !settings.relayEnabled || !effectiveVolcKey) {
        rejectWsUpgrade(socket, 402, "Payment Required");
        return;
      }
      concurrencyKey = `voucher:${voucher.code}`;
      const curAsr = activeAsrConcurrency.get(concurrencyKey) || 0;
      if (curAsr >= 2) {
        rejectWsUpgrade(socket, 429, "Too Many Requests");
        return;
      }
      maxSessionMs = Math.min(180_000, Math.max(5_000, Math.ceil(remSec * 1000) + 3_000));
      sessionPrincipal = { kind: "voucher", voucher };
    } else {
      const verified = verifyJwtDetailed(rawToken);
      if (!verified.ok || !verified.claims?.uid) {
        const authCode = verified.reason === "expired" ? "auth_expired" : "auth_invalid";
        rejectWsUpgrade(socket, 401, "Unauthorized", { "X-TypeZero-Auth-Error": authCode });
        return;
      }
      const user = db.findUserById(verified.claims.uid);
      if (!user) {
        rejectWsUpgrade(socket, 401, "Unauthorized", { "X-TypeZero-Auth-Error": "auth_invalid" });
        return;
      }
      const budget = db.getBudgetSnapshot();
      const trial = evaluateUserTrial(user);
      if (user.is_banned || !trial?.canUseAsr || !budget.withinBudget || !effectiveVolcKey) {
        rejectWsUpgrade(socket, 402, "Payment Required");
        return;
      }
      concurrencyKey = `user:${user.id}`;
      const curAsr = activeAsrConcurrency.get(concurrencyKey) || 0;
      if (curAsr >= 2) {
        rejectWsUpgrade(socket, 429, "Too Many Requests");
        return;
      }
      const balRemSec = Math.ceil(Math.max(0, Number(user.balance_micro_cny || 0)) / Math.max(1, ASR_MICRO_CNY_PER_SEC));
      const quotaSecLimit = Number(user.trial_asr_quota_sec || 0) > 0
        ? Math.max(0, Number(user.trial_asr_quota_sec) - Number(user.asr_seconds_used || 0))
        : Infinity;
      const effectiveRemSec = Math.min(balRemSec, quotaSecLimit);
      maxSessionMs = Math.min(180_000, Math.max(5_000, Math.ceil(effectiveRemSec * 1000) + 3_000));
      sessionPrincipal = { kind: "user", user };
    }

    wss.handleUpgrade(req, socket, head, (clientWs) => {
      const curAsrNow = activeAsrConcurrency.get(concurrencyKey) || 0;
      activeAsrConcurrency.set(concurrencyKey, curAsrNow + 1);
      const startedAt = Date.now();
      let billed = false;
      let clientFrameCount = 0;
      let upstreamValidFrames = 0;
      let upstreamFailed = false;
      let clientAlive = true;
      let pendingBytes = 0;
      const pendingFrames = [];

      clientWs.on("pong", () => { clientAlive = true; });
      const heartbeatTimer = setInterval(() => {
        if (!clientAlive) {
          clientWs.terminate();
          return;
        }
        clientAlive = false;
        try {
          if (clientWs.readyState === WebSocket.OPEN) clientWs.ping();
        } catch {}
      }, 25_000);
      if (typeof heartbeatTimer.unref === "function") heartbeatTimer.unref();

      const upstreamWs = new WebSocket(effectiveUpstreamAsrWsUrl, {
        headers: {
          "X-Api-Key": effectiveVolcKey,
          "X-Api-Resource-Id": VOLC_RESOURCE_ID,
          "X-Api-Connect-Id": crypto.randomUUID(),
          "X-Api-Request-Id": crypto.randomUUID(),
        },
      });

      // Hard max session duration (180s or remaining balance/voucher duration)
      const maxTimer = setTimeout(() => {
        try {
          clientWs.close(1000, "Max session duration reached");
          upstreamWs.close();
        } catch {}
      }, maxSessionMs);

      const finalizeBilling = () => {
        if (billed) return;
        billed = true;
        clearTimeout(maxTimer);
        clearInterval(heartbeatTimer);
        const cur = activeAsrConcurrency.get(concurrencyKey) || 1;
        if (cur <= 1) activeAsrConcurrency.delete(concurrencyKey);
        else activeAsrConcurrency.set(concurrencyKey, cur - 1);

        // Never deduct user balance or voucher quota when upstream ASR failed (WS error/abnormal close or 0x0F protocol error frame)
        // before delivering any valid recognition frames!
        if (upstreamFailed && upstreamValidFrames === 0) {
          return;
        }

        const rawDurSec = Math.max(0.1, (Date.now() - startedAt) / 1000);
        if (sessionPrincipal.kind === "voucher") {
          // Ignore tiny handshake probe (2 frames: init + 100ms silent frame) from session count / heavy billing
          const isQuickProbe = clientFrameCount <= 2 && rawDurSec < 0.8;
          if (isQuickProbe) return;
          const durSec = Math.max(0.5, rawDurSec);
          const costMicro = Math.max(10, Math.round(durSec * ASR_MICRO_CNY_PER_SEC));
          const { voucher: updatedVoucher, justExhausted } = db.recordVoucherUsage({
            code: sessionPrincipal.voucher.code,
            durationSeconds: durSec,
            model: VOLC_RESOURCE_ID,
            costMicroCny: costMicro,
            countSession: true,
          });
          if (justExhausted && updatedVoucher) {
            void notifyFeishuVoucherExhausted(updatedVoucher);
          }
          checkAndDispatchBudgetAlerts();
        } else {
          const user = sessionPrincipal.user;
          const durSec = Math.max(0.5, rawDurSec);
          const costMicro = Math.max(10, Math.round(durSec * ASR_MICRO_CNY_PER_SEC));
          db.deductUsage({
            userId: user.id,
            email: user.email,
            service: "asr",
            model: VOLC_RESOURCE_ID,
            units: Number(durSec.toFixed(2)),
            costMicroCny: costMicro,
          });
          // Grant a 20s one-shot grace window so the trailing LLM polish for this final sentence never fails mid-flight
          recentAsrFinishGrace.set(user.id, Date.now() + 20_000);
          checkAndDispatchBudgetAlerts();
        }
      };

      upstreamWs.on("open", () => {
        for (const frame of pendingFrames) {
          upstreamWs.send(frame, { binary: true });
        }
        pendingFrames.length = 0;
      });

      upstreamWs.on("message", (data, isBinary) => {
        const buf = Buffer.isBuffer(data) ? data : (data instanceof ArrayBuffer ? Buffer.from(data) : null);
        // Volcengine Seed-ASR binary frame header byte 1 upper nibble `0x0F` = Server Error Response
        const isVolcErrorFrame = Boolean(isBinary && buf && buf.length >= 4 && ((buf[1] >> 4) === 0x0f));
        if (isVolcErrorFrame) {
          upstreamFailed = true;
        } else {
          upstreamValidFrames += 1;
        }
        if (clientWs.readyState === WebSocket.OPEN) {
          clientWs.send(data, { binary: isBinary });
        }
      });

      upstreamWs.on("close", (code) => {
        if (Number(code) >= 1002 && Number(code) !== 1005) {
          upstreamFailed = true;
        }
        finalizeBilling();
        if (clientWs.readyState === WebSocket.OPEN) clientWs.close();
      });

      upstreamWs.on("error", () => {
        upstreamFailed = true;
        finalizeBilling();
        if (clientWs.readyState === WebSocket.OPEN) clientWs.close(1011, "Upstream ASR error");
      });

      clientWs.on("message", (data) => {
        clientAlive = true;
        clientFrameCount += 1;
        if (upstreamWs.readyState === WebSocket.OPEN) {
          upstreamWs.send(data, { binary: true });
        } else if (upstreamWs.readyState === WebSocket.CONNECTING && pendingFrames.length < 100) {
          const byteLen = Buffer.isBuffer(data) ? data.length : Buffer.byteLength(String(data));
          if (pendingBytes + byteLen <= 512 * 1024) {
            pendingBytes += byteLen;
            pendingFrames.push(data);
          }
        }
      });

      clientWs.on("close", () => {
        finalizeBilling();
        if (upstreamWs.readyState === WebSocket.OPEN || upstreamWs.readyState === WebSocket.CONNECTING) {
          upstreamWs.close();
        }
      });

      clientWs.on("error", () => {
        finalizeBilling();
        upstreamWs.terminate();
      });
    });
  });

  server.on("close", () => {
    if (db.saveTimer) {
      clearTimeout(db.saveTimer);
      db.saveTimer = null;
    }
    upstreamKeepAliveAgent?.destroy?.().catch?.(() => {});
  });

  return { app, server, db, signJwt: signAppJwt, verifyJwt, verifyJwtDetailed, hashOtp, notifyFeishuVoucherExhausted, evaluateUserTrial, checkAndDispatchBudgetAlerts };
}

if (require.main === module) {
  createApp()
    .then(({ server, db }) => {
      server.listen(PORT, "127.0.0.1", () => {
        console.log(`TypeZero Cloud Gateway listening on http://127.0.0.1:${PORT}`);
        // Warm release manifest immediately & keep fresh every 10 min in background
        getLatestReleaseManifest(db, { forceRefresh: true }).catch(() => {});
        setInterval(() => {
          refreshReleaseManifestFromGitHub(db).catch(() => {});
        }, 10 * 60 * 1000).unref();
        setInterval(() => {
          db.pruneExpiredRecords();
          db.scheduleSave();
        }, 6 * 3600 * 1000).unref();
      });
      const shutdown = () => {
        db.flushSync();
        process.exit(0);
      };
      process.on("SIGINT", shutdown);
      process.on("SIGTERM", shutdown);
    })
    .catch((err) => {
      console.error("Failed to start TypeZero Cloud Gateway:", err);
      process.exit(1);
    });
}

module.exports = {
  createApp,
  MICRO_PER_CNY,
  JWT_TTL_SEC,
  JWT_REFRESH_REMAINING_SEC,
  resolveJwtTtlSec,
  resolveJwtRefreshRemainingSec,
  signJwt,
  verifyJwt,
  verifyJwtDetailed,
  resolveHedgeThinkingMode,
  buildLlmUpstreamPayload,
  resolveLocalWindowsFallback,
  resolveAssetSha256,
  extractSha256FromDigest,
  createMailerTransportConfig,
  checkRateLimit,
  releaseRateLimit,
  pruneRateWindows,
};
