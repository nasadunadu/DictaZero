#!/usr/bin/env bash
# Production .app Bundle & Notarized .dmg Cryptographic/Binary Integrity Verifier (R2 Gate)
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=/dev/null
. "$ROOT_DIR/VERSION"

APP_BUNDLE="${1:-$ROOT_DIR/build.noindex/TypeZero.app}"
DMG_PATH=""
if [ "${2:-}" = "--dmg" ] && [ -n "${3:-}" ]; then
    DMG_PATH="$3"
fi

BIN="$APP_BUNDLE/Contents/MacOS/TypeZero"
echo "==> [Bundle-Verify] Auditing $APP_BUNDLE (expected v${VERSION})..."

[ -x "$BIN" ] || { echo "  ✗ Missing executable: $BIN" >&2; exit 1; }

# 1. Production Binary Purity (0 test suite symbols leaked into shipping binary)
if grep -Eq 'SelfTestSuite|TypeZeroTests|CoordinatorHarness' < <(nm "$BIN" 2>/dev/null || true); then
    echo "  ✗ Test symbols leaked into production TypeZero binary!" >&2
    exit 1
fi
echo "  ✓ Production binary symbol table is pure (0 test/QA symbols)."

# 2. Dynamic Library @rpath Purity (zero hardcoded machine paths; skip line 1 header)
otool_out="$(otool -L "$BIN" | tail -n +2)"
if ! grep -q '@rpath/libsherpa-onnx-c-api.dylib' <<< "$otool_out" || ! grep -q '@rpath/libonnxruntime.dylib' <<< "$otool_out"; then
    echo "  ✗ Missing @rpath linkage for Sherpa/ONNX dylibs:" >&2
    echo "$otool_out" >&2
    exit 1
fi
if grep -Eq '/Users/|/opt/homebrew/|/usr/local/' <<< "$otool_out"; then
    echo "  ✗ Hardcoded local build-machine dylib path leaked into binary:" >&2
    echo "$otool_out" >&2
    exit 1
fi
echo "  ✓ @rpath dylib linkage clean (zero local machine paths)."

# 3. Required Bundle Resources
[ -s "$APP_BUNDLE/Contents/Resources/AppIcon.icns" ] || { echo "  ✗ Missing AppIcon.icns" >&2; exit 1; }
[ -s "$APP_BUNDLE/Contents/Frameworks/libsherpa-onnx-c-api.dylib" ] || { echo "  ✗ Missing embedded libsherpa-onnx-c-api.dylib" >&2; exit 1; }
[ -s "$APP_BUNDLE/Contents/Frameworks/libonnxruntime.dylib" ] || { echo "  ✗ Missing embedded libonnxruntime.dylib" >&2; exit 1; }
pet_audio_count="$(find "$APP_BUNDLE/Contents/Resources/PetAudio" -type f 2>/dev/null | wc -l | tr -d ' ')"
[ "${pet_audio_count:-0}" -ge 5 ] || { echo "  ✗ Incomplete PetAudio bundle resources (${pet_audio_count})" >&2; exit 1; }
echo "  ✓ Embedded Frameworks, AppIcon & PetAudio (${pet_audio_count} clips) verified."

# 4. Code Signature, Entitlements & Plist Version
codesign --verify --deep --strict "$APP_BUNDLE"
ent_out="$(codesign -d --entitlements :- "$APP_BUNDLE" 2>/dev/null || true)"
grep -q 'com.apple.security.device.audio-input' <<< "$ent_out" || { echo "  ✗ Missing audio-input entitlement!" >&2; exit 1; }
plist_ver="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_BUNDLE/Contents/Info.plist")"
[ "$plist_ver" = "$VERSION" ] || { echo "  ✗ Info.plist version ($plist_ver) != VERSION ($VERSION)" >&2; exit 1; }
echo "  ✓ Codesign --deep --strict, audio-input entitlement & Info.plist (v${plist_ver}) verified."

# 5. Live Binary @rpath Smoke Execution
"$BIN" --verify-bundle

# 6. Optional Notarized DMG Verification & Read-Only Mount Cold-Launch Smoke
if [ -n "$DMG_PATH" ]; then
    echo "==> [DMG-Verify] Auditing installer image: $DMG_PATH..."
    [ -s "$DMG_PATH" ] || { echo "  ✗ DMG missing or empty: $DMG_PATH" >&2; exit 1; }
    if [ "${ALLOW_UNNOTARIZED:-0}" != "1" ]; then
        xcrun stapler validate "$DMG_PATH"
        spctl -a -t open --context context:primary-signature -v "$DMG_PATH"
        echo "  ✓ Apple Notarization ticket & Gatekeeper spctl verified."
    fi
    MNT_TMP="$(mktemp -d -t tz_dmg_verify)"
    cleanup_mnt() {
        hdiutil detach "$MNT_TMP" -quiet -force 2>/dev/null || true
        /usr/bin/trash "$MNT_TMP" 2>/dev/null || true
    }
    trap cleanup_mnt EXIT
    hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MNT_TMP" -quiet
    [ -L "$MNT_TMP/Applications" ] || { echo "  ✗ DMG missing /Applications symlink" >&2; exit 1; }
    "$MNT_TMP/TypeZero.app/Contents/MacOS/TypeZero" --verify-bundle
    cleanup_mnt
    trap - EXIT
    echo "  ✓ Mounted DMG layout & cold-start smoke verified."
fi
