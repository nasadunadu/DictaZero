# Universal 4-Tier Automated QA & Release Justfile (Reusable across macOS / Cloud / Web repos)
set shell := ["bash", "-euo", "pipefail", "-c"]

# List all available QA and release recipes
default:
    @just --list

# Auto-route QA tier (T0/T1/T2) based on git diff paths
qa:
    ./scripts/qa.sh --auto

# T0 (<1.2s): Static AST SwiftLint, Gitleaks, ShellCheck, Lychee offline & 6-surface VERSION check
lint:
    ./scripts/qa.sh --tier t0

# Alias for T0 quick check
qa-t0:
    ./scripts/qa.sh --tier t0

# T1 (~4-8s): T0 + Hermetic Swift Testing + Golden JSON Corpus + Visual Snapshots + Cloud tests
qa-t1:
    ./scripts/qa.sh --tier t1

# T2 (~20-35s): Full Release (-O) Swift Testing + Coordinator Races + 200x Chaos/RSS + Cloud Coverage + .app Verify
qa-t2:
    ./scripts/qa.sh --tier t2

# T3 (Release Gate): T2 + Live Dual-ASR/LLM SLA Smoke Benchmark
qa-t3:
    ./scripts/qa.sh --tier t3

# Re-record visual regression reference PNGs in Tests/TypeZeroTests/__Snapshots__/
snapshots:
    TZ_RECORD_SNAPSHOTS=1 swift test --scratch-path .build-test --filter VisualSnapshotTests

# Atomically bump SemVer + Build across VERSION, Swift, Cask, and all 5 website HTML pages
bump version build="":
    if [ -n "{{build}}" ]; then ./scripts/bump-version.sh "{{version}}" "{{build}}"; else ./scripts/bump-version.sh "{{version}}"; fi

# Package, sign, Apple-notarize, staple, auto-sync Cask SHA-256 & mount-verify DMG (single-compile T3 + ULFO)
package-dmg:
    ./scripts/qa.sh --tier t3 --skip-bundle
    ./scripts/package-dmg.sh

# Probe live production website, /api/version, macOS DMG & Windows fallback links (online-only)
probe-live:
    ./scripts/qa.sh --probe-only

# Check latest GitHub Actions CI status on main (exits non-zero if RED)
ci-status:
    ./scripts/check-ci-gate.sh --status --branch main

# Enforce pre-publish GitHub Actions CI green gate on main
ci-gate:
    ./scripts/check-ci-gate.sh --pre-publish --branch main

# Deploy lightweight static website (+ optional stapled DMG) to ECS and probe live HTTP 200
deploy-site dmg="":
    if [ -n "{{dmg}}" ]; then ./scripts/deploy-site.sh --dmg "{{dmg}}"; else ./scripts/deploy-site.sh; fi

# Push main/tag, upload GitHub Release & ECS DMG concurrently, restart cloud cache, and probe HTTP 200
publish notes="":
    ./scripts/publish-release.sh {{ if notes != "" { "--notes " + quote(notes) } else { "" } }}
