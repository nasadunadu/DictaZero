#!/usr/bin/env bash
# Unified 4-Tier Path-Aware Automated Regression Orchestrator (Reusable across projects)
# Usage:
#   ./scripts/qa.sh [--auto] [--min-tier t0|t1|t2]
#   ./scripts/qa.sh --tier <t0|t1|t2|t3> [--skip-bundle] [--online-probe]
#   ./scripts/qa.sh --probe-only
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

# Isolate SwiftPM test scratch cache from production `.build/` to eliminate
# `--enable-testability` release cache thrashing between `swift test` and `swift build`.
SWIFT_TEST_SCRATCH="${SWIFT_TEST_SCRATCH:-$ROOT_DIR/.build-test}"

# Local Swift type-checker latency budget (paired with -warnings-as-errors in Package.swift):
# catches monolithic SwiftUI views locally before they time out on older macos-15 CI compilers
# while leaving headroom for LegacyCoreParitySuite's linear Debug test runner (~667ms).
SWIFT_TYPECHECK_FLAGS=()
if [ "${CI:-}" != "true" ] && [ "${TZ_SKIP_TYPECHECK_BUDGET:-0}" != "1" ]; then
    SWIFT_TYPECHECK_FLAGS=(
        -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=800
        -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=250
    )
fi

MODE="auto"
TIER="t1"
MIN_TIER="t0"
ONLINE_PROBE=0
SKIP_BUNDLE=0
PROBE_ONLY=0

while [ $# -gt 0 ]; do
    case "$1" in
        --auto) MODE="auto"; shift ;;
        --tier) MODE="explicit"; TIER="${2:-t1}"; shift 2 ;;
        --min-tier) MIN_TIER="${2:-t1}"; shift 2 ;;
        --online-probe) ONLINE_PROBE=1; shift ;;
        --skip-bundle) SKIP_BUNDLE=1; shift ;;
        --probe-only) PROBE_ONLY=1; ONLINE_PROBE=1; MODE="explicit"; TIER="probe"; shift ;;
        *) echo "Unknown argument: $1" >&2; exit 1 ;;
    esac
done

tier_rank() {
    case "$1" in
        t0) echo 0 ;;
        t1) echo 1 ;;
        t2) echo 2 ;;
        t3) echo 3 ;;
        *)  echo 1 ;;
    esac
}

rank_to_tier() {
    case "$1" in
        0) echo "t0" ;;
        1) echo "t1" ;;
        2) echo "t2" ;;
        *) echo "t3" ;;
    esac
}

collect_changed_paths() {
    local dirty_paths branch_paths cur_branch
    dirty_paths="$(git status --porcelain 2>/dev/null | awk '{print $NF}' || true)"
    cur_branch="$(git branch --show-current 2>/dev/null || echo "")"
    if [ -n "$cur_branch" ] && [ "$cur_branch" != "main" ] && git show-ref --verify --quiet refs/heads/main; then
        branch_paths="$(git diff --name-only main...HEAD 2>/dev/null || true)"
    else
        # On main trunk (e.g. post-merge verification): inspect first-parent diff of latest merge/commit
        branch_paths="$(git diff --name-only HEAD~1..HEAD 2>/dev/null || true)"
    fi
    printf "%s\n%s\n" "$dirty_paths" "$branch_paths" | sed '/^$/d' | sort -u
}

CHANGED_PATHS="$(collect_changed_paths)"
REASON="explicit --tier $TIER"

if [ "$MODE" = "auto" ]; then
    detected_rank=0
    REASON="docs/site static-only diff"
    if [ -z "$CHANGED_PATHS" ]; then
        detected_rank=1
        REASON="clean tree default baseline"
    elif grep -Eq '^(Sources/TypeZero/(DictationCore|Audio|System|Lexicon)/|Sources/CSherpaOnnx/|Sources/TypeZero/Core/(AppState(\+[^/]+)?|AppUpdater|CloudAuthClient)\.swift$|Package\.swift$|cloud/(server|db)\.js$)' <<< "$CHANGED_PATHS"; then
        detected_rank=2
        REASON="core audio/dictation/system/updater/cloud-gateway paths touched"
    elif grep -Eq '^(Sources/|Tests/|Resources/|scripts/|cloud/)' <<< "$CHANGED_PATHS"; then
        detected_rank=1
        REASON="standard UI/Pet/Lexicon/script/test paths touched"
    fi

    min_rank="$(tier_rank "$MIN_TIER")"
    if [ "$detected_rank" -lt "$min_rank" ]; then
        detected_rank="$min_rank"
        REASON="${REASON} (enforced --min-tier ${MIN_TIER})"
    fi
    TIER="$(rank_to_tier "$detected_rank")"
fi

START_EPOCH="$(python3 -c 'import time; print(int(time.time()*1000))')"
echo "=================================================================="
echo "  TypeZero Automated Regression Harness · Tier: $(echo "$TIER" | tr '[:lower:]' '[:upper:]')"
echo "  Trigger Reason: $REASON"
echo "=================================================================="

# ---------------- T0: Static AST, Secrets, Links & Version SSOT ----------------
if [ "$PROBE_ONLY" -eq 0 ]; then
    "$ROOT_DIR/scripts/qa-lint.sh"
fi

CLOUD_TOUCHED=0
if [ -z "$CHANGED_PATHS" ] || grep -q '^cloud/' <<< "$CHANGED_PATHS"; then
    CLOUD_TOUCHED=1
fi

if [ "$TIER" = "t0" ]; then
    if [ "$CLOUD_TOUCHED" -eq 1 ]; then
        echo "==> [T0-Cloud] Running Cloud Gateway test suite..."
        (cd "$ROOT_DIR/cloud" && npm test)
    fi
fi

# ---------------- T1: Fast Hermetic Swift Testing + Snapshot + Cloud ----------------
if [ "$TIER" = "t1" ]; then
    echo "==> [T1-Swift] Running hermetic Swift Testing + Golden Corpus + Visual Snapshots..."
    swift test --scratch-path "$SWIFT_TEST_SCRATCH" "${SWIFT_TYPECHECK_FLAGS[@]}" --filter "GoldenCorpusTests|storageEmojiAndSemVerBoundaries|LegacyCoreParityTests/runAllHistoricalInvariants|VisualSnapshotTests|PersonalizationEngineTests|LocalizationTests|AuditP0RegressionTests|SecondaryAuditV075RegressionTests|CursorMicrojumpAndClipboardTests|SpeedArchitectureU0ToU6Tests"
    if [ "$CLOUD_TOUCHED" -eq 1 ]; then
        echo "==> [T1-Cloud] Running Cloud Gateway REST + WS test suite..."
        (cd "$ROOT_DIR/cloud" && npm test)
    fi
fi

# ---------------- T2 & T3: Release -O Compiler, Coordinator Races, 200x Chaos, RSS, Cloud Coverage & .app Verify ----------------
if [ "$TIER" = "t2" ] || [ "$TIER" = "t3" ]; then
    if [ "$TIER" = "t3" ]; then
        echo "==> [T3-Swift-Release] Running ALL Swift Testing suites + Live Dual-ASR SLA Smoke in single Release (-O) pass..."
        TZ_RUN_HARDWARE_AUDIO_TEST=1 TZ_RUN_LIVE_ASR_SMOKE=1 swift test -c release --scratch-path "$SWIFT_TEST_SCRATCH" "${SWIFT_TYPECHECK_FLAGS[@]}"
    else
        echo "==> [T2-Swift-Release] Running ALL Swift Testing suites under Release (-O) + Live Mic AUHAL check..."
        TZ_RUN_HARDWARE_AUDIO_TEST=1 swift test -c release --scratch-path "$SWIFT_TEST_SCRATCH" "${SWIFT_TYPECHECK_FLAGS[@]}"
    fi

    echo "==> [T2-Cloud-Coverage] Running Cloud Gateway full REST + Binary WS + SSE + Coverage suite..."
    (cd "$ROOT_DIR/cloud" && npm test && npm run test:coverage)

    if [ "$SKIP_BUNDLE" -eq 0 ]; then
        echo "==> [T2-Bundle] Building signed production TypeZero.app & verifying binary/rpath/codesign purity..."
        "$ROOT_DIR/scripts/build-app.sh"
        "$ROOT_DIR/scripts/verify-app-bundle.sh" "$ROOT_DIR/build.noindex/TypeZero.app"
    else
        echo "==> [T2-Bundle] Skipping duplicate .app build (--skip-bundle; delegated to package-dmg.sh)."
    fi
fi

if [ "$ONLINE_PROBE" -eq 1 ]; then
    echo "==> [T3-Online-Probe] Verifying live production endpoints on https://dictazero.mykkai.com ..."
    # shellcheck source=/dev/null
    . "$ROOT_DIR/VERSION"
    for url in \
        "https://dictazero.mykkai.com/" \
        "https://dictazero.mykkai.com/en/" \
        "https://dictazero.mykkai.com/ja/" \
        "https://dictazero.mykkai.com/guide/"; do
        code="$(curl -sIL -o /dev/null -w '%{http_code}' --max-time 10 "$url")"
        [ "$code" = "200" ] || { echo "  ✗ Live page $url returned HTTP $code" >&2; exit 1; }
    done
    manifest_json="$(curl -fsSL --max-time 10 "https://dictazero.mykkai.com/api/version?refresh=1")"
    python3 - "$manifest_json" "$VERSION" <<'PY'
import json, re, subprocess, sys
m = json.loads(sys.argv[1])
expected_ver = sys.argv[2]
assert m.get("ok") is True, "api/version ok != true"
assert m.get("version") == expected_ver, f"Live api/version ({m.get('version')}) != {expected_ver}"
mac = m.get("macos") or {}
mac_url = mac.get("dmgUrl", "")
mac_sha = str(mac.get("sha256") or "").strip().lower()
win_url = (m.get("windows") or {}).get("setupUrl", "")
assert mac_url, "Missing macos.dmgUrl in live /api/version"
assert re.fullmatch(r"[a-f0-9]{64}", mac_sha), f"Invalid/missing macos.sha256 in live /api/version: {mac_sha!r}"
assert win_url, "Missing windows.setupUrl fallback in live /api/version"
for label, u in [("macOS DMG", mac_url), ("macOS SHA256", f"{mac_url}.sha256"), ("Windows Setup", win_url)]:
    res = subprocess.run(
        ["curl", "-sIL", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "12", "-A", "TypeZero-QA-Probe/1.0", u],
        capture_output=True, text=True, check=False
    )
    code = int(res.stdout.strip() or "0")
    assert 200 <= code < 400, f"{label} URL {u} returned HTTP {code} (rc={res.returncode})"
sha_res = subprocess.run(
    ["curl", "-fsSL", "--max-time", "10", "-A", "TypeZero-QA-Probe/1.0", f"{mac_url}.sha256"],
    capture_output=True, text=True, check=True
)
sidecar_m = re.search(r"\b([a-f0-9]{64})\b", sha_res.stdout, re.I)
assert sidecar_m and sidecar_m.group(1).lower() == mac_sha, "Live /api/version macos.sha256 does not match .dmg.sha256 sidecar"
print(f"  ✓ Live /api/version (v{m['version']}, sha256={mac_sha[:12]}…) + macOS & Windows download assets verified HTTP 200.")
PY
fi

END_EPOCH="$(python3 -c 'import time; print(int(time.time()*1000))')"
ELAPSED_MS=$((END_EPOCH - START_EPOCH))
mkdir -p "$ROOT_DIR/build.noindex"
cat > "$ROOT_DIR/build.noindex/qa-last-report.json" <<EOF
{
  "ok": true,
  "tier": "${TIER}",
  "reason": "${REASON}",
  "elapsedMs": ${ELAPSED_MS}
}
EOF

echo "=================================================================="
echo "  ✅ QA PASS · Tier $(echo "$TIER" | tr '[:lower:]' '[:upper:]') completed in ${ELAPSED_MS}ms"
echo "=================================================================="
