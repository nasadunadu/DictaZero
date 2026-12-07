#!/usr/bin/env bash
set -euo pipefail

# TypeZero developer-machine build cache hygiene script.
# Moves stale Rust/Tauri targets, inactive worktree `.build` caches, old trial DMGs,
# and optional `~/.cache/uv` entries to macOS Trash (reversible, zero destructive `rm`).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GIT_COMMON_DIR="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
if [[ -n "$GIT_COMMON_DIR" && "$(basename "$GIT_COMMON_DIR")" == ".git" ]]; then
  REPO_ROOT="$(dirname "$GIT_COMMON_DIR")"
else
  REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
fi
DRY_RUN=0
KEEP_DAYS=7
KEEP_DMGS=2
INCLUDE_UV=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --keep-days) KEEP_DAYS="${2:-7}"; shift 2 ;;
    --keep-dmgs) KEEP_DMGS="${2:-2}"; shift 2 ;;
    --include-uv) INCLUDE_UV=1; shift ;;
    -h|--help)
      echo "Usage: $0 [--dry-run] [--keep-days 7] [--keep-dmgs 2] [--include-uv]"
      exit 0
      ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

trash_path() {
  local target="$1"
  local reason="$2"
  [[ -e "$target" ]] || return 0
  local size
  size="$(du -sh "$target" 2>/dev/null | awk '{print $1}')"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[dry-run] trash ($size) $target  # $reason"
  else
    echo "[clean] trashing ($size) $target  # $reason"
    /usr/bin/trash "$target"
  fi
}

is_older_than_days() {
  local target="$1"
  local days="$2"
  [[ -e "$target" ]] || return 1
  local now mtime age_days
  now="$(date +%s)"
  mtime="$(stat -f %m "$target" 2>/dev/null || echo "$now")"
  age_days=$(( (now - mtime) / 86400 ))
  [[ "$age_days" -ge "$days" ]]
}

# 1. Windows Tauri/Rust target/ incremental cache (often 10GB+ on macOS dev machines)
RUST_TARGET="$REPO_ROOT/windows/src-tauri/target"
if [[ -d "$RUST_TARGET" ]]; then
  if is_older_than_days "$RUST_TARGET" "$KEEP_DAYS"; then
    trash_path "$RUST_TARGET" "Rust/Tauri target older than ${KEEP_DAYS}d"
  else
    # Even within KEEP_DAYS, prune debug/incremental artifacts if target exceeds 4GB
    target_kb="$(du -sk "$RUST_TARGET" 2>/dev/null | awk '{print $1}')"
    if [[ "${target_kb:-0}" -gt 4194304 && -d "$RUST_TARGET/debug" ]]; then
      trash_path "$RUST_TARGET/debug" "Rust debug cache (>4GB total target)"
    fi
    if [[ "${target_kb:-0}" -gt 4194304 && -d "$RUST_TARGET/release/incremental" ]]; then
      trash_path "$RUST_TARGET/release/incremental" "Rust release incremental cache (>4GB total target)"
    fi
  fi
fi

# 2. Stale SwiftPM .build & .build-test caches inside inactive worktrees (older than KEEP_DAYS)
if [[ -d "$REPO_ROOT/.worktrees" ]]; then
  for wt_build in "$REPO_ROOT"/.worktrees/*/.build "$REPO_ROOT"/.worktrees/*/.build-test; do
    [[ -d "$wt_build" ]] || continue
    if is_older_than_days "$wt_build" "$KEEP_DAYS"; then
      trash_path "$wt_build" "worktree Swift build cache older than ${KEEP_DAYS}d"
    fi
  done
fi

# 3. Older local DMG artifacts in dist/ (keep newest KEEP_DMGS files)
if [[ -d "$REPO_ROOT/dist" ]]; then
  idx=0
  while IFS= read -r dmg; do
    [[ -n "$dmg" ]] || continue
    idx=$((idx + 1))
    if [[ "$idx" -gt "$KEEP_DMGS" ]]; then
      trash_path "$dmg" "old DMG beyond newest ${KEEP_DMGS}"
    fi
  done < <(ls -t "$REPO_ROOT"/dist/*.dmg 2>/dev/null || true)
fi

# 4. Optional Python uv global cache prune (outside TypeZero, opt-in via --include-uv)
if [[ "$INCLUDE_UV" -eq 1 && -d "$HOME/.cache/uv" ]]; then
  if command -v uv >/dev/null 2>&1; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
      echo "[dry-run] uv cache prune"
    else
      echo "[clean] running uv cache prune"
      uv cache prune
    fi
  else
    trash_path "$HOME/.cache/uv" "stale uv cache"
  fi
fi

echo "✅ Cache hygiene check completed."
