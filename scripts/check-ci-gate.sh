#!/usr/bin/env bash
# GitHub Actions CI Health & Post-Push Verification Gate
# Prevents stacking new releases on top of a red main CI and verifies pushed HEAD turns green.
# Usage:
#   ./scripts/check-ci-gate.sh --status [--branch main]
#   ./scripts/check-ci-gate.sh --pre-publish [--branch main]
#   ./scripts/check-ci-gate.sh --wait-sha <commit_sha> [--branch main] [--timeout 900]
set -euo pipefail

WORKFLOW="${CI_WORKFLOW:-ci.yml}"
BRANCH="main"
MODE="status"
TARGET_SHA=""
TIMEOUT_SEC=900
POLL_SEC=10

while [ $# -gt 0 ]; do
    case "$1" in
        --status) MODE="status"; shift ;;
        --pre-publish) MODE="pre-publish"; shift ;;
        --wait-sha) MODE="wait-sha"; TARGET_SHA="${2:-}"; shift 2 ;;
        --branch) BRANCH="${2:-main}"; shift 2 ;;
        --workflow) WORKFLOW="${2:-ci.yml}"; shift 2 ;;
        --timeout) TIMEOUT_SEC="${2:-900}"; shift 2 ;;
        -h|--help)
            echo "Usage: $0 [--status | --pre-publish | --wait-sha <sha>] [--branch main] [--workflow ci.yml] [--timeout 900]"
            exit 0
            ;;
        *) echo "Unknown argument: $1" >&2; exit 1 ;;
    esac
done

if ! command -v gh >/dev/null 2>&1; then
    if [ "${ALLOW_OFFLINE_PUBLISH:-0}" = "1" ]; then
        echo "  ! [CI-Gate] gh CLI missing, bypassed via ALLOW_OFFLINE_PUBLISH=1." >&2
        exit 0
    fi
    echo "  ✗ [CI-Gate] gh CLI not found; cannot verify GitHub Actions CI status (set ALLOW_OFFLINE_PUBLISH=1 only for offline emergencies)." >&2
    exit 1
fi

if [ "$MODE" = "wait-sha" ] && [ -z "$TARGET_SHA" ]; then
    echo "  ✗ [CI-Gate] --wait-sha requires a commit SHA." >&2
    exit 1
fi

python3 - "$MODE" "$WORKFLOW" "$BRANCH" "$TARGET_SHA" "$TIMEOUT_SEC" "$POLL_SEC" <<'PY'
import json, os, subprocess, sys, time

mode, workflow, branch, target_sha, timeout_s, poll_s = (
    sys.argv[1],
    sys.argv[2],
    sys.argv[3],
    sys.argv[4],
    int(sys.argv[5]),
    int(sys.argv[6]),
)
allow_recovery = os.environ.get("ALLOW_RECOVERY_FROM_RED_CI", "0") == "1"
allow_offline = os.environ.get("ALLOW_OFFLINE_PUBLISH", "0") == "1"

def fetch_runs(limit: int = 15):
    cmd = [
        "gh", "run", "list",
        "--workflow", workflow,
        "--branch", branch,
        "--limit", str(limit),
        "--json", "databaseId,headSha,status,conclusion,displayTitle,event,url",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        if allow_offline:
            print(f"  ! [CI-Gate] Unable to query GitHub Actions ({res.stderr.strip()}); bypassed via ALLOW_OFFLINE_PUBLISH=1.", file=sys.stderr)
            sys.exit(0)
        print(f"  ✗ [CI-Gate] Failed to query GitHub Actions CI status: {res.stderr.strip()}", file=sys.stderr)
        sys.exit(1)
    runs = json.loads(res.stdout or "[]")
    return [r for r in runs if r.get("event") in ("push", "workflow_dispatch")]

def print_failed_tail(run_id: int) -> None:
    res = subprocess.run(["gh", "run", "view", str(run_id), "--log-failed"], capture_output=True, text=True)
    raw = [ln for ln in (res.stdout or "").splitlines() if ln.strip()]
    # Drop trailing runner Post job cleanup noise so the real error lines surface cleanly
    lines = []
    for ln in raw:
        if "Post job cleanup." in ln:
            break
        lines.append(ln)
    if not lines:
        lines = raw
    if lines:
        print("  --- [CI Failure Root Cause] ---", file=sys.stderr)
        for ln in lines[-20:]:
            print(f"    {ln}", file=sys.stderr)

def count_consecutive_failures(completed_runs) -> int:
    n = 0
    for r in completed_runs:
        if r.get("conclusion") == "success":
            break
        n += 1
    return n

if mode in ("status", "pre-publish"):
    runs = fetch_runs(20)
    if not runs:
        print(f"  ! [CI-Gate] No push/dispatch runs found for {workflow} on branch '{branch}'.")
        sys.exit(0)

    completed = [r for r in runs if r.get("status") == "completed"]
    in_flight = [r for r in runs if r.get("status") != "completed"]

    if not completed:
        top = in_flight[0]
        print(f"  ! [CI-Gate] Latest {workflow} run #{top['databaseId']} ({top['headSha'][:7]}) is still {top['status']}.")
        if mode == "pre-publish" and not allow_recovery:
            print("  ✗ [CI-Gate] Wait for in-progress CI run to finish green before publishing.", file=sys.stderr)
            sys.exit(1)
        sys.exit(0)

    latest = completed[0]
    concl = latest.get("conclusion") or "unknown"
    streak = count_consecutive_failures(completed)
    sha7 = (latest.get("headSha") or "")[:7]
    rid = latest["databaseId"]
    title = latest.get("displayTitle", "")

    if concl == "success":
        print(f"  ✓ [CI-Gate] '{branch}' CI is GREEN (run #{rid} · {sha7} · {title}).")
        if in_flight:
            cur = in_flight[0]
            print(f"  ! [CI-Gate] Note: newer run #{cur['databaseId']} ({cur['headSha'][:7]}) is currently {cur['status']}.")
        sys.exit(0)

    print(
        f"  ✗ [CI-Gate] '{branch}' CI is RED: latest completed run #{rid} ({sha7}) finished with '{concl}' "
        f"(consecutive non-green runs: {streak}).",
        file=sys.stderr,
    )
    print(f"    Commit : {title}", file=sys.stderr)
    print(f"    Inspect: gh run view {rid} --log-failed", file=sys.stderr)
    if mode == "status":
        sys.exit(1)

    if allow_recovery:
        print(
            "  ! [CI-Gate] ALLOW_RECOVERY_FROM_RED_CI=1 set: permitting recovery push/publish; "
            "post-push CI verification remains MANDATORY.",
            file=sys.stderr,
        )
        sys.exit(0)

    print(
        "  ✗ [CI-Gate] Refusing to publish/stack a new release on top of a RED main CI! "
        "Fix CI first (or set ALLOW_RECOVERY_FROM_RED_CI=1 ONLY when pushing the verified CI recovery commit).",
        file=sys.stderr,
    )
    sys.exit(1)

elif mode == "wait-sha":
    deadline = time.monotonic() + timeout_s
    seen_run_id = None
    print(f"  -> [CI-Gate] Waiting for GitHub Actions ({workflow}) on commit {target_sha[:7]} (timeout={timeout_s}s)...")
    while time.monotonic() < deadline:
        runs = fetch_runs(15)
        match = next((r for r in runs if (r.get("headSha") or "").startswith(target_sha)), None)
        if match is not None:
            rid = match["databaseId"]
            status = match.get("status", "unknown")
            concl = match.get("conclusion") or ""
            if seen_run_id != rid:
                seen_run_id = rid
                print(f"  -> [CI-Gate] Tracking run #{rid}: {match.get('url', '')}")
            if status == "completed":
                if concl == "success":
                    print(f"  ✓ [CI-Gate] Commit {target_sha[:7]} passed CI GREEN (run #{rid})!")
                    sys.exit(0)
                print(f"  ✗ [CI-Gate] Commit {target_sha[:7]} FAILED CI with conclusion='{concl}' (run #{rid})!", file=sys.stderr)
                print(f"    Inspect: gh run view {rid} --log-failed", file=sys.stderr)
                print_failed_tail(rid)
                sys.exit(1)
        time.sleep(poll_s)

    print(f"  ✗ [CI-Gate] Timed out after {timeout_s}s waiting for {workflow} on commit {target_sha[:7]}.", file=sys.stderr)
    sys.exit(1)
PY
