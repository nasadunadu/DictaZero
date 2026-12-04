#!/usr/bin/env bash
# Atomic Single-Source-of-Truth Version Bumper across all 6 repo surfaces
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if [ $# -lt 1 ]; then
    echo "Usage: $0 <new_semver> [new_build_number]" >&2
    exit 1
fi

# shellcheck source=/dev/null
. "$ROOT_DIR/VERSION"
OLD_VER="$VERSION"
OLD_BUILD="$BUILD"
NEW_VER="${1#v}"
NEW_BUILD="${2:-$((OLD_BUILD + 1))}"

python3 - "$ROOT_DIR" "$OLD_VER" "$NEW_VER" "$NEW_BUILD" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
old_ver, new_ver, new_build = sys.argv[2], sys.argv[3], sys.argv[4]

(root / "VERSION").write_text(f"VERSION={new_ver}\nBUILD={new_build}\n", encoding="utf-8")

up_path = root / "Sources/TypeZero/Core/AppUpdater.swift"
up_txt = up_path.read_text(encoding="utf-8")
up_txt = re.sub(r'(compiledVersion\s*=\s*")[^"]+(")', rf'\g<1>{new_ver}\2', up_txt)
up_path.write_text(up_txt, encoding="utf-8")

cask_path = root / "Casks/typezero.rb"
if cask_path.exists():
    cask_txt = cask_path.read_text(encoding="utf-8")
    cask_txt = re.sub(r'(version\s+")[^"]+(")', rf'\g<1>{new_ver}\2', cask_txt)
    cask_path.write_text(cask_txt, encoding="utf-8")

for rel in [
    "site/index.html",
    "site/en/index.html",
    "site/ja/index.html",
    "site/vs-typeless/index.html",
    "site/vs-shandianshuo/index.html",
]:
    p = root / rel
    if p.exists():
        txt = p.read_text(encoding="utf-8").replace(old_ver, new_ver)
        p.write_text(txt, encoding="utf-8")
PY

echo "==> Bumped TypeZero from v${OLD_VER} (Build ${OLD_BUILD}) -> v${NEW_VER} (Build ${NEW_BUILD})."
"$ROOT_DIR/scripts/qa-lint.sh" --site-only
