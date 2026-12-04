"use strict";

const { describe, it } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const { resolveLocalWindowsFallback } = require("../server");

describe("TypeZero Cloud /api/version Local ECS Windows Fallback", () => {
  it("picks highest numeric SemVer Windows setup installer, pairs portable zip & sha256", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "tz-win-fallback-"));
    try {
      fs.writeFileSync(path.join(tmp, "TypeZero-v0.5.2-Windows-x64-setup.exe"), "old");
      fs.writeFileSync(path.join(tmp, "TypeZero-v0.5.7-Windows-x64-setup.exe"), "mid");
      fs.writeFileSync(path.join(tmp, "TypeZero-v0.5.10-Windows-x64-setup.exe"), "newest-win-binary");
      fs.writeFileSync(path.join(tmp, "TypeZero-v0.5.10-Windows-x64-portable.zip"), "zip");
      fs.writeFileSync(
        path.join(tmp, "TypeZero-v0.5.10-Windows-x64-setup.exe.sha256"),
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  TypeZero-v0.5.10-Windows-x64-setup.exe\n",
      );

      const res = resolveLocalWindowsFallback(tmp, "https://typezero.mykkai.com", "nasadunadu/TypeZero");
      assert.ok(res);
      assert.equal(res.version, "0.5.10");
      assert.equal(res.tag, "v0.5.10");
      assert.equal(res.setupUrl, "https://typezero.mykkai.com/downloads/TypeZero-v0.5.10-Windows-x64-setup.exe");
      assert.equal(
        res.fallbackSetupUrl,
        "https://github.com/nasadunadu/TypeZero/releases/download/v0.5.10/TypeZero-v0.5.10-Windows-x64-setup.exe",
      );
      assert.equal(res.portableUrl, "https://typezero.mykkai.com/downloads/TypeZero-v0.5.10-Windows-x64-portable.zip");
      assert.equal(res.sizeBytes, Buffer.byteLength("newest-win-binary"));
      assert.equal(res.sha256, "a".repeat(64));
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("returns null safely when downloads directory has no Windows installers", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "tz-win-empty-"));
    try {
      fs.writeFileSync(path.join(tmp, "TypeZero-v0.6.18-macOS-arm64.dmg"), "dmg");
      assert.equal(resolveLocalWindowsFallback(tmp, "https://typezero.mykkai.com", "nasadunadu/TypeZero"), null);
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});
