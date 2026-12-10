#!/usr/bin/env bash
# Standardized Static Quality, Security & Version-Sync Gate (Reusable across projects)
# Runs in <1s: 6-Surface Version SSOT + Gitleaks + ShellCheck + Node Syntax + Lychee Offline + SwiftLint AST
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

MODE="${1:---all}"

echo "==> [QA-Lint 1/7] Checking canonical VERSION consistency across all 6 surfaces..."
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

for cask_name in ("dictazero.rb", "typezero.rb"):
    cask_path = root / "Casks" / cask_name
    if cask_path.exists():
        cask = cask_path.read_text(encoding="utf-8")
        m_cask = re.search(r'version\s+"([^"]+)"', cask)
        if not m_cask or m_cask.group(1) != ver:
            errors.append(f"Casks/{cask_name} version={m_cask.group(1) if m_cask else 'missing'} != VERSION ({ver})")
        if not re.search(r'sha256\s+"([a-f0-9]{64})"', cask):
            errors.append(f"Casks/{cask_name} missing valid 64-hex sha256")

site_pages = [
    ("site/index.html", True),
    ("site/en/index.html", True),
    ("site/ja/index.html", True),
    ("site/vs-typeless/index.html", False),
    ("site/vs-shandianshuo/index.html", False),
]
dmg_re = re.compile(r"(?:DictaZero|TypeZero)-v([0-9]+\.[0-9]+\.[0-9]+)-macOS-arm64\.dmg")
jsonld_re = re.compile(r'"softwareVersion"\s*:\s*"([^"]+)"')
reltag_re = re.compile(r"github\.com/nasadunadu/DictaZero/releases/tag/v([0-9]+\.[0-9]+\.[0-9]+)")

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

echo "==> [QA-Lint 2/7] Running Gitleaks secret & credential scan..."
gitleaks dir . --no-banner --redact
echo "  ✓ Zero leaked credentials."

echo "==> [QA-Lint 3/7] Running ShellCheck on automation scripts..."
chmod +x scripts/*.sh
shellcheck scripts/*.sh
echo "  ✓ All shell scripts clean."

echo "==> [QA-Lint 4/7] Checking Node.js syntax (cloud & hooks)..."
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

echo "==> [QA-Lint 5/7] Running Lychee offline static link & asset check + SEO/GEO audit..."
find "$ROOT_DIR/site" -name '*.html' ! -name 'google*.html' -exec \
    lychee --config "$ROOT_DIR/.lychee.toml" --offline --root-dir "$ROOT_DIR/site" {} +
python3 "$ROOT_DIR/scripts/seo-audit.py"
echo "  ✓ All website HTML internal links, assets & SEO/GEO invariants verified."

if [ "$MODE" != "--site-only" ]; then
    echo "==> [QA-Lint 6/7] Running SwiftLint AST safety gate (--strict)..."
    swiftlint lint --strict --quiet
    echo "  ✓ SwiftLint strict AST gate passed (0 force-unwraps / 0 force-try / 0 force-cast)."
fi

echo "==> [QA-Lint 7/7] Checking architecture & policy invariants..."
python3 - "$ROOT_DIR" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
errors = []

# 1. Windows CI must stay manual/PR-scoped (never auto-triggered on macOS v* tags)
win_wf = root / ".github/workflows/build-windows.yml"
if win_wf.exists():
    wf_txt = win_wf.read_text(encoding="utf-8")
    if re.search(r"^\s*tags\s*:", wf_txt, re.M):
        errors.append(".github/workflows/build-windows.yml must not auto-trigger on git tags (keep workflow_dispatch + PR windows/**)")

# 2. Prevent monolithic bloat in AppState.swift (extract new subsystems into AppState+<Feature>.swift extensions)
app_state = root / "Sources/TypeZero/Core/AppState.swift"
if app_state.exists():
    line_count = len(app_state.read_text(encoding="utf-8").splitlines())
    max_lines = 2350
    if line_count > max_lines:
        errors.append(f"Sources/TypeZero/Core/AppState.swift has {line_count} lines (budget <= {max_lines}); extract new logic into AppState+<Feature>.swift")

# 3. Keep DeepSeek thinking disabled in PolishEngine to protect sub-300ms TTFT
polish = root / "Sources/TypeZero/DictationCore/PolishEngine.swift"
if polish.exists():
    p_txt = polish.read_text(encoding="utf-8")
    if 'payload["thinking"] = ["type": "disabled"]' not in p_txt:
        errors.append('PolishEngine.swift missing payload["thinking"] = ["type": "disabled"] latency guard')

# 4. Prevent stray shared symlinks/caches from leaking into git tracked index
import subprocess
tracked_out = subprocess.run(["git", "-C", str(root), "ls-files"], capture_output=True, text=True).stdout.splitlines()
forbidden_tracked = ("cloud/node_modules", "Vendor", "site/media", ".lane-owner.json")
for tf in tracked_out:
    if any(tf == f or tf.startswith(f + "/") for f in forbidden_tracked):
        errors.append(f"Forbidden local symlink/cache tracked in git: {tf}")

# 5. Enforce explicit Sendable on all public *Error enums in Sources/TypeZero/
err_enum_re = re.compile(r"^\s*public\s+enum\s+(\w*Error)\s*:\s*([^{]+)\{", re.M)
for swift_file in (root / "Sources/TypeZero").rglob("*.swift"):
    txt = swift_file.read_text(encoding="utf-8")
    for m in err_enum_re.finditer(txt):
        if "Sendable" not in m.group(2):
            rel = swift_file.relative_to(root)
            errors.append(f"{rel}: public enum {m.group(1)} must explicitly conform to Sendable")

# 6. Ban third-party Python packages in scripts/ (must stay stdlib-only so clean CI runners never break)
import ast
stdlib_names = set(getattr(sys, "stdlib_module_names", ()))
if stdlib_names:
    def check_py_source(src: str, label: str) -> None:
        try:
            tree = ast.parse(src)
        except SyntaxError:
            return
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    top = alias.name.split(".")[0]
                    if top not in stdlib_names:
                        errors.append(f"{label}: third-party Python import '{top}' is forbidden in scripts/ (use stdlib or native Swift)")
            elif isinstance(node, ast.ImportFrom) and node.module and node.level == 0:
                top = node.module.split(".")[0]
                if top not in stdlib_names:
                    errors.append(f"{label}: third-party Python import '{top}' is forbidden in scripts/ (use stdlib or native Swift)")

    for py_file in (root / "scripts").glob("*.py"):
        check_py_source(py_file.read_text(encoding="utf-8"), py_file.relative_to(root).as_posix())
    heredoc_re = re.compile(r"<<'?(PY[A-Z0-9_]*)'?\n(.*?)\n\1\b", re.S)
    for sh_file in (root / "scripts").glob("*.sh"):
        sh_txt = sh_file.read_text(encoding="utf-8")
        for m in heredoc_re.finditer(sh_txt):
            check_py_source(m.group(2), sh_file.relative_to(root).as_posix())

# 7. Prevent SwiftUI type-checker timeouts on older CI compilers (e.g. macos-15)
#    Cap single `var <name>: some View` / `func <name>(...) -> some View` blocks to <= 260 lines.
MAX_VIEW_LINES = 260
view_decl_re = re.compile(r"\b(?:var\s+(\w+)\s*:\s*some\s+View|func\s+(\w+)\s*\([^)]*\)\s*->\s*some\s+View)\b")

def measure_brace_block_lines(lines: list[str], start_idx: int) -> int:
    depth = 0
    started = False
    in_block_comment = False
    in_multiline_str = False
    for j in range(start_idx, len(lines)):
        line = lines[j]
        i = 0
        n = len(line)
        in_str = False
        while i < n:
            if in_block_comment:
                if line[i:i+2] == "*/":
                    in_block_comment = False
                    i += 2
                else:
                    i += 1
                continue
            if in_multiline_str:
                if line[i:i+3] == '"""':
                    in_multiline_str = False
                    i += 3
                else:
                    i += 1
                continue
            if in_str:
                if line[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if line[i] == '"':
                    in_str = False
                i += 1
                continue
            if line[i:i+2] == "//":
                break
            if line[i:i+2] == "/*":
                in_block_comment = True
                i += 2
                continue
            if line[i:i+3] == '"""':
                in_multiline_str = True
                i += 3
                continue
            if line[i] == '"':
                in_str = True
                i += 1
                continue
            ch = line[i]
            if ch == "{":
                depth += 1
                started = True
            elif ch == "}":
                depth -= 1
                if started and depth == 0:
                    return j - start_idx + 1
            i += 1
    return len(lines) - start_idx

for swift_file in sorted((root / "Sources/TypeZero").rglob("*.swift")):
    lines = swift_file.read_text(encoding="utf-8").splitlines()
    for idx, line in enumerate(lines):
        stripped = line.lstrip()
        if stripped.startswith("//"):
            continue
        m = view_decl_re.search(line)
        if not m:
            continue
        # Only inspect declarations with an opening brace on the same or immediate next line
        if "{" not in line and (idx + 1 >= len(lines) or "{" not in lines[idx + 1]):
            continue
        block_lines = measure_brace_block_lines(lines, idx)
        if block_lines > MAX_VIEW_LINES:
            sym = m.group(1) or m.group(2)
            rel = swift_file.relative_to(root).as_posix()
            errors.append(
                f"{rel}:{idx+1}: SwiftUI view '{sym}' spans {block_lines} lines (budget <= {MAX_VIEW_LINES}); "
                "split into @ViewBuilder sub-properties or child Views to prevent CI Swift type-checker timeouts"
            )

# 8. Keep GitHub Actions CI pre-publish & post-push gate wired in publish-release.sh
pub_script = root / "scripts/publish-release.sh"
if pub_script.exists():
    pub_txt = pub_script.read_text(encoding="utf-8")
    if "check-ci-gate.sh" not in pub_txt or "--pre-publish" not in pub_txt or "--wait-sha" not in pub_txt:
        errors.append("scripts/publish-release.sh must enforce scripts/check-ci-gate.sh (--pre-publish and --wait-sha)")

if errors:
    for e in errors:
        print(f"  ✗ {e}", file=sys.stderr)
    sys.exit(1)
print("  ✓ Architecture & policy invariants verified (Windows CI cadence, AppState line budget, DeepSeek thinking guard, clean index, Sendable errors, stdlib-only scripts, SwiftUI view budget, release CI gate).")
PY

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

# Localization integrity gate (zh-Hans / en / ja key parity & zero missing L10n references)
L10N_DIR="Sources/TypeZero/Resources/Localization"
if [ -d "$L10N_DIR" ]; then
    for lang in zh-Hans en ja; do
        plutil -lint "$L10N_DIR/${lang}.lproj/Localizable.strings" >/dev/null
    done
    python3 - "$L10N_DIR" <<'PYEOF'
import os, re, sys

l10n_dir = sys.argv[1]
langs = ["zh-Hans", "en", "ja"]
key_re = re.compile(r'^\s*"([^"]+)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$')

tables = {}
for lang in langs:
    path = os.path.join(l10n_dir, f"{lang}.lproj", "Localizable.strings")
    keys = {}
    dups = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            m = key_re.match(line)
            if m:
                k, v = m.group(1), m.group(2)
                if k in keys:
                    dups.append(k)
                keys[k] = v
    if dups:
        print(f"  ✗ Localization Gate: duplicate keys in {lang}: {dups[:10]}", file=sys.stderr)
        sys.exit(1)
    tables[lang] = keys

base = set(tables["zh-Hans"].keys())
for lang in langs[1:]:
    other = set(tables[lang].keys())
    missing = sorted(base - other)
    extra = sorted(other - base)
    if missing or extra:
        print(f"  ✗ Localization Gate: key mismatch in {lang} (missing={missing[:10]}, extra={extra[:10]})", file=sys.stderr)
        sys.exit(1)

used_re = re.compile(r'L10n\.[tf]\(\s*"([^"]+)"')
used = set()
for root, _, files in os.walk("Sources/TypeZero"):
    for fn in files:
        if fn.endswith(".swift"):
            with open(os.path.join(root, fn), encoding="utf-8") as f:
                used.update(used_re.findall(f.read()))

missing_in_tables = sorted(used - base)
if missing_in_tables:
    print(f"  ✗ Localization Gate: keys referenced in Swift but missing from Localizable.strings: {missing_in_tables[:15]}", file=sys.stderr)
    sys.exit(1)
print(f"  ✓ Localization Gate: zh-Hans/en/ja parity OK ({len(base)} keys, {len(used)} referenced)")
PYEOF
fi
