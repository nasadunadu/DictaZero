#!/usr/bin/env bash
# Deploy lightweight static website (excluding heavy downloads/hero assets) and optional notarized DMG to ECS,
# then verify live HTTP/2 200 endpoints via qa.sh --online-probe.
# Usage:
#   ./scripts/deploy-site.sh [--dmg <path/to/TypeZero-vX.Y.Z-macOS-arm64.dmg>] [--dry-run]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

REMOTE_HOST="${TYPEZERO_SITE_HOST:-deploy@k.mykkai.com}"
REMOTE_DIR="${TYPEZERO_SITE_DIR:-/srv/typezero-site}"
DMG_PATH=""
DRY_RUN=0

while [ $# -gt 0 ]; do
    case "$1" in
        --dmg) DMG_PATH="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        *) echo "Unknown argument: $1" >&2; exit 1 ;;
    esac
done

if [ -n "$DMG_PATH" ]; then
    [ -s "$DMG_PATH" ] || { echo "✗ DMG not found or empty: $DMG_PATH" >&2; exit 1; }
    if [ "$DRY_RUN" -eq 0 ]; then
        xcrun stapler validate "$DMG_PATH"
    fi
fi

echo "==> [Deploy-Site 1/3] Syncing lightweight static site -> ${REMOTE_HOST}:${REMOTE_DIR}/"
if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] tar -C site --exclude='downloads' --exclude='hero-typezero.png' --exclude='.DS_Store' -czf - . | ssh ${REMOTE_HOST} 'tar -xzf - -C ${REMOTE_DIR}'"
else
    # shellcheck disable=SC2029
    tar -C "$ROOT_DIR/site" \
        --exclude='downloads' \
        --exclude='hero-typezero.png' \
        --exclude='.DS_Store' \
        -czf - . | ssh "$REMOTE_HOST" "tar -xzf - -C '${REMOTE_DIR}'"
fi

if [ -n "$DMG_PATH" ]; then
    echo "==> [Deploy-Site 2/3] Uploading stapled DMG separately -> ${REMOTE_HOST}:${REMOTE_DIR}/downloads/"
    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  [dry-run] scp '${DMG_PATH}' '${REMOTE_HOST}:${REMOTE_DIR}/downloads/'"
    else
        scp "$DMG_PATH" "${REMOTE_HOST}:${REMOTE_DIR}/downloads/"
    fi
else
    echo "==> [Deploy-Site 2/3] No --dmg provided; skipping DMG upload."
fi

echo "==> [Deploy-Site 3/3] Probing live https://dictazero.mykkai.com/ ..."
if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] ./scripts/qa.sh --tier t0 --online-probe"
else
    "$ROOT_DIR/scripts/qa.sh" --tier t0 --online-probe
fi
