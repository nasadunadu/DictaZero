#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="TypeZero"
DMG_BRAND="DictaZero"
if [ -f "$ROOT_DIR/VERSION" ]; then
    # shellcheck source=/dev/null
    . "$ROOT_DIR/VERSION"
fi
VERSION="${VERSION:-0.6.17}"
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build.noindex}"
DIST_DIR="$ROOT_DIR/dist"
DMG_PATH="$DIST_DIR/${DMG_BRAND}-v${VERSION}-macOS-arm64.dmg"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
if [ -z "$NOTARY_PROFILE" ]; then
    for cand in ScreenCapture-Notary TypeZeroNotary; do
        if xcrun notarytool history --keychain-profile "$cand" >/dev/null 2>&1; then
            NOTARY_PROFILE="$cand"
            break
        fi
    done
    NOTARY_PROFILE="${NOTARY_PROFILE:-ScreenCapture-Notary}"
fi

echo "==> 1. Building & signing ${APP_NAME}.app v${VERSION}..."
BUILD_DIR="$BUILD_DIR" "$ROOT_DIR/scripts/build-app.sh"
"$ROOT_DIR/scripts/verify-app-bundle.sh" "$BUILD_DIR/${APP_NAME}.app"

mkdir -p "$DIST_DIR"
STAGE_DIR="$(mktemp -d -t typezero_dmg_stage)"
trap '/usr/bin/trash "$STAGE_DIR" 2>/dev/null || true' EXIT

# Prevent Spotlight (mds_stores) from indexing mounted DMG volumes and blocking eject
touch "$STAGE_DIR/.metadata_never_index"
ditto "$BUILD_DIR/${APP_NAME}.app" "$STAGE_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGE_DIR/Applications"

cat > "$STAGE_DIR/首次安装说明.txt" <<'EOF'
言说输入法（DictaZero）快速安装指南
====================================

1. 将「言说输入法（DictaZero）」图标拖入右侧「Applications」文件夹；
2. 打开言说输入法（若首次打开遇到 macOS 安全提示，前往「系统设置 → 隐私与安全性」底部点一次「仍要打开」，或在终端执行：xattr -cr /Applications/TypeZero.app）；
3. 按首次弹出的引导页：开启麦克风与辅助功能权限 -> 选择言说自研引擎或填入自有 API 密钥 -> 选定快捷键即可在任意输入框开口成文。
EOF

if [ -f "$DMG_PATH" ]; then
    /usr/bin/trash "$DMG_PATH" 2>/dev/null || true
fi

DMG_FORMAT="${DMG_FORMAT:-ULFO}"
echo "==> 2. Packaging compressed ${DMG_FORMAT} installer DMG..."
hdiutil create \
    -volname "${DMG_BRAND} v${VERSION}" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format "$DMG_FORMAT" \
    "$DMG_PATH" >/dev/null

SIGN_HASH="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application:/ {print $2; exit}')"
if [ -n "$SIGN_HASH" ]; then
    codesign --force --timestamp --sign "$SIGN_HASH" "$DMG_PATH"
    echo "==> 3. Signed DMG with Developer ID certificate ($SIGN_HASH)"
fi

# Automatic Apple Cloud Notarization + Stapling (fail-fast unless ALLOW_UNNOTARIZED=1 for local test builds)
if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    echo "==> 4. Submitting DMG to Apple Notary Service (profile: $NOTARY_PROFILE)..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    echo "==> 5. Notarization & ticket stapling complete! Zero Gatekeeper warnings on any Mac."
elif [ "${ALLOW_UNNOTARIZED:-0}" = "1" ]; then
    echo "==> [Warn] ALLOW_UNNOTARIZED=1 set; skipping Apple Notarization for local test build."
else
    echo "==> [ERROR] Apple Notarization profile '$NOTARY_PROFILE' not found. Refusing to ship unnotarized DMG!" >&2
    echo "    Set ALLOW_UNNOTARIZED=1 only for local test builds." >&2
    exit 1
fi

STAPLED_SHA="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
mkdir -p "$ROOT_DIR/site/downloads"
echo "${STAPLED_SHA}  $(basename "$DMG_PATH")" > "$ROOT_DIR/site/downloads/$(basename "$DMG_PATH").sha256"
if [ "${ALLOW_UNNOTARIZED:-0}" != "1" ]; then
    for cask_file in "$ROOT_DIR/Casks/dictazero.rb" "$ROOT_DIR/Casks/typezero.rb"; do
        [ -f "$cask_file" ] || continue
        python3 - "$cask_file" "$VERSION" "$STAPLED_SHA" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
ver, sha = sys.argv[2], sys.argv[3]
t = p.read_text(encoding="utf-8")
t = re.sub(r'(version\s+")[^"]+(")', rf'\g<1>{ver}\2', t)
t = re.sub(r'(sha256\s+")[a-f0-9]{64}(")', rf'\g<1>{sha}\2', t)
p.write_text(t, encoding="utf-8")
PY
    done
    echo "==> 6. Auto-synced stapled SHA-256 ($STAPLED_SHA) into Casks/{dictazero,typezero}.rb & site/downloads/"
fi

"$ROOT_DIR/scripts/verify-app-bundle.sh" "$BUILD_DIR/${APP_NAME}.app" --dmg "$DMG_PATH"
ls -lh "$DMG_PATH"
