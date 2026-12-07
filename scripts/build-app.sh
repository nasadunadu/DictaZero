#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

INSTALL_TO_APPLICATIONS=0
for arg in "$@"; do
    case "$arg" in
        --install)
            INSTALL_TO_APPLICATIONS=1
            ;;
        *)
            echo "Unknown option: $arg (expected optional --install)" >&2
            exit 1
            ;;
    esac
done

APP_NAME="TypeZero"
# Read canonical SemVer + Build number from root VERSION file
VERSION_FILE="$ROOT_DIR/VERSION"
if [ -f "$VERSION_FILE" ]; then
    # shellcheck source=/dev/null
    . "$VERSION_FILE"
fi
VERSION="${VERSION:-0.6.17}"
BUILD="${BUILD:-40}"
# Use .noindex suffix so macOS Spotlight / Apps Launcher never indexes local build artifacts as duplicate apps
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build.noindex}"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
ENTITLEMENTS_FILE="$ROOT_DIR/Resources/TypeZero.entitlements"
SHERPA_LIB_DIR="$ROOT_DIR/Vendor/sherpa-onnx-v1.13.8-osx-arm64-shared-no-tts-lib/lib"

if [ ! -d "$SHERPA_LIB_DIR" ]; then
    echo "==> Fetching sherpa-onnx runtime first..."
    "$ROOT_DIR/scripts/setup-vendor.sh"
fi

echo "==> Building ${APP_NAME} v${VERSION} with SenseVoice-Small native C++ runtime..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"

mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$FRAMEWORKS_DIR"
touch "$BUILD_DIR/.metadata_never_index"
cp "$BIN_PATH" "$MACOS_DIR/${APP_NAME}"
chmod +x "$MACOS_DIR/${APP_NAME}"

# Embed sherpa-onnx & onnxruntime dylibs inside Contents/Frameworks
cp -f "$SHERPA_LIB_DIR/libsherpa-onnx-c-api.dylib" "$FRAMEWORKS_DIR/"
cp -f "$SHERPA_LIB_DIR/libonnxruntime.dylib" "$FRAMEWORKS_DIR/"
chmod 755 "$FRAMEWORKS_DIR/libsherpa-onnx-c-api.dylib" "$FRAMEWORKS_DIR/libonnxruntime.dylib"

# Embed TypeZero 2.0 studio UIKitAssets PNG textures inside Contents/Resources/UIKitAssets
if [ -d "$ROOT_DIR/Resources/UIKitAssets" ]; then
    mkdir -p "$RESOURCES_DIR/UIKitAssets"
    cp -f "$ROOT_DIR/Resources/UIKitAssets/"*.png "$RESOURCES_DIR/UIKitAssets/" 2>/dev/null || true
fi

# Embed Desktop Pet audio assets (Clack-Clack mechanical switch WAVs + duel/bicker M4As)
if [ -d "$ROOT_DIR/Resources/PetAudio" ]; then
    mkdir -p "$RESOURCES_DIR/PetAudio"
    cp -f "$ROOT_DIR/Resources/PetAudio/"*.m4a "$RESOURCES_DIR/PetAudio/" 2>/dev/null || true
    cp -f "$ROOT_DIR/Resources/PetAudio/"*.wav "$RESOURCES_DIR/PetAudio/" 2>/dev/null || true
fi

# Embed Localization .lproj string tables (zh-Hans / en / ja) + SwiftPM resource bundle
if [ -d "$ROOT_DIR/Sources/TypeZero/Resources/Localization" ]; then
    mkdir -p "$RESOURCES_DIR/Localization"
    cp -R "$ROOT_DIR/Sources/TypeZero/Resources/Localization/"* "$RESOURCES_DIR/Localization/"
fi
SPM_RES_BUNDLE="$(dirname "$BIN_PATH")/TypeZero_TypeZeroKit.bundle"
if [ -d "$SPM_RES_BUNDLE" ]; then
    ditto "$SPM_RES_BUNDLE" "$RESOURCES_DIR/TypeZero_TypeZeroKit.bundle"
fi

# Provide localized macOS display name & permission dialog descriptions (InfoPlist.strings)
mkdir -p "$RESOURCES_DIR/zh-Hans.lproj" "$RESOURCES_DIR/en.lproj" "$RESOURCES_DIR/ja.lproj"
cat > "$RESOURCES_DIR/zh-Hans.lproj/InfoPlist.strings" <<'EOF'
"CFBundleDisplayName" = "言说输入法";
"CFBundleName" = "言说输入法";
"NSMicrophoneUsageDescription" = "言说输入法需要访问麦克风以通过本地或云端语音引擎实时转写文字。";
"NSSpeechRecognitionUsageDescription" = "言说输入法备用系统语音识别权限。";
EOF
cat > "$RESOURCES_DIR/en.lproj/InfoPlist.strings" <<'EOF'
"CFBundleDisplayName" = "DictaZero";
"CFBundleName" = "DictaZero";
"NSMicrophoneUsageDescription" = "DictaZero needs microphone access to transcribe your speech in real time using local or cloud speech engines.";
"NSSpeechRecognitionUsageDescription" = "Optional macOS system speech recognition fallback for DictaZero.";
EOF
cat > "$RESOURCES_DIR/ja.lproj/InfoPlist.strings" <<'EOF'
"CFBundleDisplayName" = "言説入力";
"CFBundleName" = "言説入力";
"NSMicrophoneUsageDescription" = "言説入力はローカルまたはクラウド音声エンジンでリアルタイムに文字起こしを行うため、マイクへのアクセスが必要です。";
"NSSpeechRecognitionUsageDescription" = "言説入力の予備システム音声認識権限です。";
EOF

ICON_CACHE_DIR="$BUILD_DIR/.icon-cache"
ICON_CACHE_ICNS="$ICON_CACHE_DIR/AppIcon.icns"
ICON_CACHE_HASH="$ICON_CACHE_DIR/AppIcon.sha256"
ICON_SRC_PNG="$ROOT_DIR/Resources/UIKitAssets/brand-logo.png"
ICON_GEN_SCRIPT="$ROOT_DIR/scripts/generate-icon.swift"
if [ -f "$ICON_SRC_PNG" ]; then
    ICON_FINGERPRINT="$(cat "$ICON_SRC_PNG" "$ICON_GEN_SCRIPT" | shasum -a 256 | awk '{print $1}')"
else
    ICON_FINGERPRINT="$(shasum -a 256 "$ICON_GEN_SCRIPT" | awk '{print $1}')"
fi

if [ -s "$ICON_CACHE_ICNS" ] && [ -f "$ICON_CACHE_HASH" ] && [ "$(cat "$ICON_CACHE_HASH")" = "$ICON_FINGERPRINT" ]; then
    cp -f "$ICON_CACHE_ICNS" "$RESOURCES_DIR/AppIcon.icns"
    echo "Reused cached AppIcon.icns (hash ${ICON_FINGERPRINT:0:12})"
else
    ICONSET_TMP="$(mktemp -d -t typezero_iconset).iconset"
    mkdir -p "$ICONSET_TMP" "$ICON_CACHE_DIR"
    if [ -f "$ICON_SRC_PNG" ]; then
        swift "$ICON_GEN_SCRIPT" "$ICONSET_TMP" --source "$ICON_SRC_PNG"
        echo "Generated unified brand AppIcon.icns from Resources/UIKitAssets/brand-logo.png"
    else
        swift "$ICON_GEN_SCRIPT" "$ICONSET_TMP"
    fi
    iconutil -c icns "$ICONSET_TMP" -o "$RESOURCES_DIR/AppIcon.icns"
    cp -f "$RESOURCES_DIR/AppIcon.icns" "$ICON_CACHE_ICNS"
    echo "$ICON_FINGERPRINT" > "$ICON_CACHE_HASH"
    /usr/bin/trash "$ICONSET_TMP" 2>/dev/null || mv "$ICONSET_TMP" ~/.Trash/ 2>/dev/null || true
fi

cat > "$CONTENTS_DIR/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>en</string>
        <string>ja</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.github.typezero.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>言说输入法</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>言说输入法需要访问麦克风以通过本地或云端语音引擎实时语音转文字。</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>言说输入法备用系统语音识别权限。</string>
</dict>
</plist>
EOF

SIGN_HASH="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application:/ {print $2; exit}')"
if [ -z "$SIGN_HASH" ]; then
    SIGN_HASH="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development:/ {print $2; exit}')"
fi

if [ -n "$SIGN_HASH" ]; then
    # Sign embedded dylibs first with identical TeamID + secure Apple timestamp so Notarization & Hardened Runtime succeed!
    codesign --force --timestamp --options runtime --sign "$SIGN_HASH" "$FRAMEWORKS_DIR/libonnxruntime.dylib"
    codesign --force --timestamp --options runtime --sign "$SIGN_HASH" "$FRAMEWORKS_DIR/libsherpa-onnx-c-api.dylib"
    codesign --force --timestamp --options runtime --entitlements "$ENTITLEMENTS_FILE" --sign "$SIGN_HASH" "$APP_BUNDLE"
    echo "==> Signed ${APP_NAME}.app + SenseVoice dylibs with Developer certificate & secure timestamp"
else
    codesign --force --sign - "$FRAMEWORKS_DIR/libonnxruntime.dylib"
    codesign --force --sign - "$FRAMEWORKS_DIR/libsherpa-onnx-c-api.dylib"
    codesign --force --entitlements "$ENTITLEMENTS_FILE" --sign - "$APP_BUNDLE"
    echo "==> Signed ${APP_NAME}.app with ad-hoc signature"
fi

if [ "$INSTALL_TO_APPLICATIONS" -eq 1 ]; then
    TARGET_APP="/Applications/${APP_NAME}.app"
    echo "==> Installing ${APP_NAME} v${VERSION} to ${TARGET_APP}..."
    osascript -e 'tell application id "io.github.typezero.macos" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6; do
        pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
        sleep 0.25
    done
    pkill -x "$APP_NAME" >/dev/null 2>&1 || true
    sleep 0.3

    if [ -d "$TARGET_APP" ]; then
        BACKUP_TRASH="$HOME/.Trash/${APP_NAME}-backup-$(date +%s).app"
        mv "$TARGET_APP" "$BACKUP_TRASH"
        echo "==> Moved previous ${TARGET_APP} to Trash (${BACKUP_TRASH})"
    fi

    ditto "$APP_BUNDLE" "$TARGET_APP"
    echo "==> Installed ${TARGET_APP}"
    open "$TARGET_APP"
fi
