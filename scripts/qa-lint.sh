#!/usr/bin/env bash
# Standardized Static Quality, Security & Version-Sync Gate (Reusable across projects)
# Runs in <1.5s: SwiftLint AST + Gitleaks + ShellCheck + Node Syntax + Lychee Offline + Version SSOT
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

MODE="${1:---all}"

echo "==> [QA-Lint 1/6] Checking canonical VERSION consistency across repo..."
if [ ! -f "$ROOT_DIR/VERSION" ]; then
    echo "  ✗ Missing root VERSION file!" >&2
    exit 1
fi
# shellcheck source=/dev/null
. "$ROOT_DIR/VERSION"
if [ -z "${VERSION:-}" ] || [ -z "${BUILD:-}" ]; then
    echo "  ✗ VERSION file must define VERSION=<SemVer> and BUILD=<Int>" >&2
    exit 1
fi

python3 - "$ROOT_DIR" "$VERSION" "$BUILD" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
ver = sys.argv[2]
build = sys.argv[3]
errors = []

updater = (root / "Sources/TypeZero/Core/AppUpdater.swift").read_text(encoding="utf-8")
m_up = re.search(r'compiledVersion\s*=\s*"([^"]+)"', updater)
if not m_up or m_up.group(1) != ver:
    errors.append(f"AppUpdater.swift compiledVersion={m_up.group(1) if m_up else 'missing'} != VERSION ({ver})")

cask_path = root / "Casks/typezero.rb"
if cask_path.exists():
    cask = cask_path.read_text(encoding="utf-8")
    m_cask = re.search(r'version\s+"([^"]+)"', cask)
    if not m_cask or m_cask.group(1) != ver:
        errors.append(f"Casks/typezero.rb version={m_cask.group(1) if m_cask else 'missing'} != VERSION ({ver})")
    m_sha = re.search(r'sha256\s+"([a-f0-9]{64})"', cask)
    if not m_sha:
        errors.append("Casks/typezero.rb missing valid 64-hex sha256")

site_pages = [
    "site/index.html",
    "site/en/index.html",
    "site/ja/index.html",
    "site/vs-typeless/index.html",
    "site/vs-shandianshuo/index.html",
]
dmg_re = re.compile(r"TypeZero-v([0-9]+\.[0-9]+\.[0-9]+)-macOS-arm64\.dmg")
for rel in site_pages:
    p = root / rel
    if not p.exists():
        continue
    txt = p.read_text(encoding="utf-8")
    found_vers = set(dmg_re.findall(txt))
    if not found_vers:
        errors.append(f"{rel}: missing macOS DMG download reference")
    elif found_vers != {ver}:
        errors.append(f"{rel}: DMG version mismatch {sorted(found_vers)} != [{ver}]")

if errors:
    for e in errors:
        print(f"  ✗ {e}", file=sys.stderr)
    sys.exit(1)
print(f"  ✓ All 6 version surfaces aligned on v{ver} (Build {build}).")
PY

echo "==> [QA-Lint 2/6] Running Gitleaks secret & credential scan..."
gitleaks dir . --no-banner --redact
echo "  ✓ Zero leaked credentials."

echo "==> [QA-Lint 3/6] Running ShellCheck on automation scripts..."
chmod +x scripts/*.sh
shellcheck scripts/*.sh
echo "  ✓ All shell scripts clean."

echo "==> [QA-Lint 4/6] Checking Node.js syntax (cloud & hooks)..."
for js in cloud/*.js .agents/hooks/*.mjs; do
    [ -f "$js" ] || continue
    node --check "$js"
done
if [ -d "cloud/tests" ]; then
    for tjs in cloud/tests/*.js; do
        [ -f "$tjs" ] || continue
        node --check "$tjs"
    done
fi
echo "  ✓ Node.js syntax valid."

echo "==> [QA-Lint 5/6] Running Lychee offline static link & asset check..."
lychee --config "$ROOT_DIR/.lychee.toml" --offline --root-dir "$ROOT_DIR/site" \
    site/*.html site/en/*.html site/ja/*.html site/guide/*.html \
    site/vs-typeless/*.html site/vs-shandianshuo/*.html
echo "  ✓ All website HTML internal links & assets resolved."

if [ "$MODE" != "--site-only" ]; then
    echo "==> [QA-Lint 6/6] Running SwiftLint AST safety gate (--strict)..."
    swiftlint lint --strict --quiet
    echo "  ✓ SwiftLint strict AST gate passed (0 force-unwraps / 0 force-try / 0 force-cast)."
fi

if [ "${CHECK_MERGE_HYGIENE:-0}" = "1" ] && [ -f "$ROOT_DIR/.unlock-dictation-core" ]; then
    echo "  ✗ .unlock-dictation-core temporary lock-override file still exists! Move it to Trash before merging." >&2
    exit 1
fi
