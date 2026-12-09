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

      const res = resolveLocalWindowsFallback(tmp, "https://dictazero.mykkai.com", "nasadunadu/DictaZero");
      assert.ok(res);
      assert.equal(res.version, "0.5.10");
      assert.equal(res.tag, "v0.5.10");
      assert.equal(res.setupUrl, "https://dictazero.mykkai.com/downloads/TypeZero-v0.5.10-Windows-x64-setup.exe");
      assert.equal(
        res.fallbackSetupUrl,
        "https://github.com/nasadunadu/DictaZero/releases/download/v0.5.10/TypeZero-v0.5.10-Windows-x64-setup.exe",
      );
      assert.equal(res.portableUrl, "https://dictazero.mykkai.com/downloads/TypeZero-v0.5.10-Windows-x64-portable.zip");
      assert.equal(res.sizeBytes, Buffer.byteLength("newest-win-binary"));
      assert.equal(res.sha256, "a".repeat(64));
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("supports new DictaZero-v* Windows installers alongside legacy TypeZero-v* filenames", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "tz-win-rebrand-"));
    try {
      fs.writeFileSync(path.join(tmp, "TypeZero-v0.5.7-Windows-x64-setup.exe"), "legacy");
      fs.writeFileSync(path.join(tmp, "DictaZero-v0.7.1-Windows-x64-setup.exe"), "rebranded");
      fs.writeFileSync(path.join(tmp, "DictaZero-v0.7.1-Windows-x64-portable.zip"), "rebranded-zip");

      const res = resolveLocalWindowsFallback(tmp, "https://dictazero.mykkai.com", "nasadunadu/DictaZero");
      assert.ok(res);
      assert.equal(res.version, "0.7.1");
      assert.equal(res.fileName, "DictaZero-v0.7.1-Windows-x64-setup.exe");
      assert.equal(res.portableUrl, "https://dictazero.mykkai.com/downloads/DictaZero-v0.7.1-Windows-x64-portable.zip");
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("returns null safely when downloads directory has no Windows installers", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "tz-win-empty-"));
    try {
      fs.writeFileSync(path.join(tmp, "DictaZero-v0.7.0-macOS-arm64.dmg"), "dmg");
      assert.equal(resolveLocalWindowsFallback(tmp, "https://dictazero.mykkai.com", "nasadunadu/DictaZero"), null);
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });
});
