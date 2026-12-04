#!/usr/bin/env bash
# Standardized Static Quality, Security & Version-Sync Gate (Reusable across projects)
# Runs in <1s: 6-Surface Version SSOT + Gitleaks + ShellCheck + Node Syntax + Lychee Offline + SwiftLint AST
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

MODE="${1:---all}"

echo "==> [QA-Lint 1/6] Checking canonical VERSION consistency across all 6 surfaces..."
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
    if not re.search(r'sha256\s+"([a-f0-9]{64})"', cask):
        errors.append("Casks/typezero.rb missing valid 64-hex sha256")

site_pages = [
    ("site/index.html", True),
    ("site/en/index.html", True),
    ("site/ja/index.html", True),
    ("site/vs-typeless/index.html", False),
    ("site/vs-shandianshuo/index.html", False),
]
dmg_re = re.compile(r"TypeZero-v([0-9]+\.[0-9]+\.[0-9]+)-macOS-arm64\.dmg")
jsonld_re = re.compile(r'"softwareVersion"\s*:\s*"([^"]+)"')
reltag_re = re.compile(r"github\.com/nasadunadu/TypeZero/releases/tag/v([0-9]+\.[0-9]+\.[0-9]+)")

for rel, check_schema in site_pages:
    p = root / rel
    if not p.exists():
        continue
    txt = p.read_text(encoding="utf-8")
    found_dmgs = set(dmg_re.findall(txt))
    if not found_dmgs:
        errors.append(f"{rel}: missing macOS DMG download link")
    elif found_dmgs != {ver}:
        errors.append(f"{rel}: DMG version drift {sorted(found_dmgs)} != [{ver}]")
    if check_schema:
        found_sv = set(jsonld_re.findall(txt))
        if found_sv != {ver}:
            errors.append(f"{rel}: JSON-LD softwareVersion {sorted(found_sv)} != [{ver}]")
        found_tags = set(reltag_re.findall(txt))
        if found_tags and found_tags != {ver}:
            errors.append(f"{rel}: GitHub release tag link {sorted(found_tags)} != [{ver}]")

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

if [ "${CHECK_TEST_DISCIPLINE:-0}" = "1" ] && [ "${ALLOW_NO_TEST_DIFF:-0}" != "1" ]; then
    cur_branch="$(git branch --show-current 2>/dev/null || true)"
    last_subj="$(git log -1 --pretty=%s 2>/dev/null || true)"
    if [[ "$cur_branch" == feat/fix-* || "$cur_branch" == fix/* || "$last_subj" =~ ^fix(\(|:) ]]; then
        diff_files="$(git diff --name-only main...HEAD 2>/dev/null || true)"
        if grep -Eq '^(Sources/|cloud/[^/]+\.js$)' <<< "$diff_files" && ! grep -Eq '^(Tests/|cloud/test)' <<< "$diff_files"; then
            echo "  ✗ Bugfix Test Discipline Gate: fix commit/branch modified production code without adding a regression test in Tests/ or cloud/tests/ (set ALLOW_NO_TEST_DIFF=1 only for pure visual pixel tweaks)." >&2
            exit 1
        fi
    fi
fi
