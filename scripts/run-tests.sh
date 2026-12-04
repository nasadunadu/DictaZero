#!/usr/bin/env bash
# Backward-compatible test entrypoint: delegates to the graded QA orchestrator (defaults to T1).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# -eq 0 ]; then
    exec "$ROOT_DIR/scripts/qa.sh" --tier t1
else
    exec "$ROOT_DIR/scripts/qa.sh" "$@"
fi
