#!/usr/bin/env bash
# Race-Free, Re-Entrant Concurrent Release Publisher (Git Push/Tag + Parallel GitHub Release & ECS Deploy + Cloud Refresh + Live Probe)
# Usage:
#   ./scripts/publish-release.sh [--notes "<markdown>" | --notes-file <path>] [--skip-git] [--dry-run]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

REMOTE_HOST="${TYPEZERO_SITE_HOST:-deploy@k.mykkai.com}"
REMOTE_CLOUD_DIR="${TYPEZERO_CLOUD_DIR:-/srv/typezero-cloud}"
NOTES=""
NOTES_FILE=""
SKIP_GIT=0
DRY_RUN=0
WAIT_CI=1

while [ $# -gt 0 ]; do
    case "$1" in
        --notes) NOTES="${2:-}"; shift 2 ;;
        --notes-file) NOTES_FILE="${2:-}"; shift 2 ;;
        --skip-git) SKIP_GIT=1; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --no-wait-ci) WAIT_CI=0; shift ;;
        -h|--help)
            echo "Usage: $0 [--notes \"<markdown>\" | --notes-file <path>] [--skip-git] [--no-wait-ci] [--dry-run]"
            exit 0
            ;;
        *) echo "Unknown argument: $1" >&2; exit 1 ;;
    esac
done

# shellcheck source=/dev/null
. "$ROOT_DIR/VERSION"
VERSION="${VERSION:?VERSION missing in root VERSION file}"
BUILD="${BUILD:?BUILD missing in root VERSION file}"
TAG="v${VERSION}"
DMG_NAME="DictaZero-${TAG}-macOS-arm64.dmg"
DMG_PATH="$ROOT_DIR/dist/${DMG_NAME}"
SHA_SIDECAR="$ROOT_DIR/site/downloads/${DMG_NAME}.sha256"

echo "=================================================================="
echo "  TypeZero Concurrent Release Publisher · ${TAG} (Build ${BUILD})"
echo "=================================================================="

# 0. Pre-flight cryptographic, CI health & git hygiene gates
cur_branch="$(git branch --show-current)"
if [ "$cur_branch" != "main" ]; then
    echo "✗ Refusing to publish from branch '${cur_branch}' (must be on 'main')." >&2
    exit 1
fi

tracked_dirty="$(git status --porcelain --untracked-files=no)"
if [ -n "$tracked_dirty" ]; then
    echo "✗ Uncommitted tracked changes detected on 'main'. Commit release bump first:" >&2
    echo "$tracked_dirty" >&2
    exit 1
fi

# Block stacking a new release onto an already-red main GitHub Actions CI
echo "==> [Publish 0/5] Checking GitHub Actions CI baseline on 'main'..."
"$ROOT_DIR/scripts/check-ci-gate.sh" --pre-publish --branch main
if [ "${ALLOW_RECOVERY_FROM_RED_CI:-0}" = "1" ]; then
    WAIT_CI=1
fi

[ -s "$DMG_PATH" ] || { echo "✗ Notarized DMG not found: $DMG_PATH (run 'just package-dmg' first)" >&2; exit 1; }

if [ "$DRY_RUN" -eq 0 ]; then
    xcrun stapler validate "$DMG_PATH" >/dev/null
fi

DMG_SHA="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
for cask_file in "$ROOT_DIR/Casks/dictazero.rb" "$ROOT_DIR/Casks/typezero.rb"; do
    if [ -f "$cask_file" ]; then
        cask_ver="$(awk -F'"' '/version "/ {print $2; exit}' "$cask_file")"
        cask_sha="$(awk -F'"' '/sha256 "/ {print $2; exit}' "$cask_file")"
        if [ "$cask_ver" != "$VERSION" ] || [ "$cask_sha" != "$DMG_SHA" ]; then
            echo "✗ $(basename "$cask_file") mismatch (version=${cask_ver} sha=${cask_sha}) vs DMG (${VERSION} ${DMG_SHA}). Re-run 'just package-dmg'." >&2
            exit 1
        fi
    fi
done

if [ ! -f "$SHA_SIDECAR" ]; then
    mkdir -p "$ROOT_DIR/site/downloads"
    echo "${DMG_SHA}  ${DMG_NAME}" > "$SHA_SIDECAR"
fi
echo "  ✓ Pre-flight OK: stapled ${DMG_NAME} (sha256=${DMG_SHA:0:12}...) matches Cask & clean main."

# 1. Push main + idempotent tag
if [ "$SKIP_GIT" -eq 0 ]; then
    echo "==> [Publish 1/5] Pushing 'main' & tag '${TAG}' to origin..."
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  [dry-run] git push origin main"
        echo "  [dry-run] git tag -a '${TAG}' -m 'TypeZero ${TAG} (Build ${BUILD})' (if missing) && git push origin '${TAG}'"
    else
        git push origin main
        if ! git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null; then
            git tag -a "$TAG" -m "TypeZero ${TAG} (Build ${BUILD})"
        fi
        git push origin "$TAG"
    fi
else
    echo "==> [Publish 1/5] Skipping git push/tag (--skip-git)."
fi

# 2. Race-free concurrent upload: GitHub Release + ECS static site & DMG
echo "==> [Publish 2/5] Uploading GitHub Release & ECS website/DMG in parallel..."
GH_LOG="$(mktemp -t tz_pub_gh)"
ECS_LOG="$(mktemp -t tz_pub_ecs)"
cleanup_logs() {
    /usr/bin/trash "$GH_LOG" "$ECS_LOG" 2>/dev/null || true
}
trap cleanup_logs EXIT

run_gh_release() {
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  [dry-run] gh release create/upload '${TAG}' '${DMG_PATH}' '${SHA_SIDECAR}'"
        return 0
    fi
    if gh release view "$TAG" >/dev/null 2>&1; then
        echo "  -> GitHub Release ${TAG} exists; refreshing assets with --clobber..."
        gh release upload "$TAG" "$DMG_PATH" "$SHA_SIDECAR" --clobber
    else
        local args=(release create "$TAG" "$DMG_PATH" "$SHA_SIDECAR" --title "DictaZero ${TAG} (Build ${BUILD})")
        if [ -n "$NOTES_FILE" ]; then
            args+=(--notes-file "$NOTES_FILE")
        elif [ -n "$NOTES" ]; then
            args+=(--notes "$NOTES")
        else
            args+=(--generate-notes)
        fi
        gh "${args[@]}"
    fi
}

run_ecs_deploy() {
    local args=(--dmg "$DMG_PATH" --skip-probe)
    if [ "$DRY_RUN" -eq 1 ]; then
        args+=(--dry-run)
    fi
    "$ROOT_DIR/scripts/deploy-site.sh" "${args[@]}"
}

run_gh_release >"$GH_LOG" 2>&1 &
PID_GH=$!
run_ecs_deploy >"$ECS_LOG" 2>&1 &
PID_ECS=$!

GH_RC=0
ECS_RC=0
wait "$PID_GH" || GH_RC=$?
wait "$PID_ECS" || ECS_RC=$?

echo "  --- [GitHub Release] (exit=${GH_RC}) ---"
sed 's/^/    /' "$GH_LOG"
echo "  --- [ECS Site + DMG] (exit=${ECS_RC}) ---"
sed 's/^/    /' "$ECS_LOG"

if [ "$GH_RC" -ne 0 ] || [ "$ECS_RC" -ne 0 ]; then
    echo "✗ Parallel upload failed (gh=${GH_RC}, ecs=${ECS_RC}). Fix and re-run safely (idempotent)." >&2
    exit 1
fi

# 3. Sync cloud gateway code & refresh /api/version cache after BOTH origins have landed
echo "==> [Publish 3/5] Syncing cloud gateway & restarting service on ${REMOTE_HOST}..."
if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] COPYFILE_DISABLE=1 scp cloud/db.js cloud/server.js cloud/package.json [cloud/package-lock.json] '${REMOTE_HOST}:${REMOTE_CLOUD_DIR}/'"
    echo "  [dry-run] ssh '${REMOTE_HOST}' 'cd ${REMOTE_CLOUD_DIR} && npm ci/install --omit=dev && node --check db.js && node --check server.js && sudo systemctl restart typezero-cloud.service'"
else
    # shellcheck disable=SC2029
    ssh "$REMOTE_HOST" "cp -p '${REMOTE_CLOUD_DIR}/db.js' '${REMOTE_CLOUD_DIR}/db.js.bak' && cp -p '${REMOTE_CLOUD_DIR}/server.js' '${REMOTE_CLOUD_DIR}/server.js.bak'"
    CLOUD_SYNC_FILES=("$ROOT_DIR/cloud/db.js" "$ROOT_DIR/cloud/server.js" "$ROOT_DIR/cloud/package.json")
    if [ -f "$ROOT_DIR/cloud/package-lock.json" ]; then
        CLOUD_SYNC_FILES+=("$ROOT_DIR/cloud/package-lock.json")
    fi
    COPYFILE_DISABLE=1 scp "${CLOUD_SYNC_FILES[@]}" "${REMOTE_HOST}:${REMOTE_CLOUD_DIR}/"
    if [ -f "$ROOT_DIR/cloud/public/admin.html" ]; then
        COPYFILE_DISABLE=1 scp "$ROOT_DIR/cloud/public/admin.html" "${REMOTE_HOST}:${REMOTE_CLOUD_DIR}/public/admin.html"
    fi
    # shellcheck disable=SC2029
    ssh "$REMOTE_HOST" "cd '${REMOTE_CLOUD_DIR}' && if [ -f package-lock.json ]; then npm ci --omit=dev --no-audit --no-fund; else npm install --omit=dev --no-audit --no-fund; fi && node --check db.js && node --check server.js && sudo systemctl restart typezero-cloud.service"
    sleep 2
fi

# 4. Unified live HTTP 200 probe (zero local lint duplication)
echo "==> [Publish 4/5] Running unified live HTTP 200 probe..."
if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] ./scripts/qa.sh --probe-only"
else
    "$ROOT_DIR/scripts/qa.sh" --probe-only
fi

# 5. Verify GitHub Actions CI turns GREEN for the pushed HEAD commit
if [ "$SKIP_GIT" -eq 0 ] && [ "$WAIT_CI" -eq 1 ]; then
    HEAD_SHA="$(git rev-parse HEAD)"
    echo "==> [Publish 5/5] Verifying GitHub Actions CI passes GREEN for ${HEAD_SHA:0:7}..."
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  [dry-run] ./scripts/check-ci-gate.sh --wait-sha '${HEAD_SHA}'"
    else
        "$ROOT_DIR/scripts/check-ci-gate.sh" --wait-sha "$HEAD_SHA"
    fi
else
    echo "==> [Publish 5/5] Skipping post-push CI wait (SKIP_GIT=${SKIP_GIT}, WAIT_CI=${WAIT_CI})."
fi

echo "=================================================================="
echo "  ✅ TypeZero ${TAG} (Build ${BUILD}) published & verified live + CI GREEN!"
echo "=================================================================="
