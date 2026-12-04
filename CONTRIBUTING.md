# Contributing to TypeZero

Thank you for your interest in contributing to **TypeZero**!

## Development Prerequisites

- macOS 14.0+ on Apple Silicon (`arm64`)
- Xcode 16+ / Swift 6 (`swift --version` >= 6.0)
- Optional QA CLI tools: `brew install swiftlint gitleaks shellcheck lychee just`

## Local Setup & Graded Regression Testing

```bash
git clone https://github.com/nasadunadu/TypeZero.git
cd TypeZero

# 1. Fetch sherpa-onnx native macOS arm64 C++ runtime
./scripts/setup-vendor.sh

# 2. Run path-aware graded regression suite (T0 static / T1 standard / T2 deep core / T3 release)
just qa          # or: ./scripts/qa.sh --auto
just qa-t1       # fast hermetic unit + golden corpus + visual snapshots
just qa-t2       # full Release (-O) + async coordinator races + 200x chaos/RSS + Cloud WS + .app verify

# 3. Build macOS .app bundle
./scripts/build-app.sh
open ./build.noindex/TypeZero.app
```

## Contribution Guidelines

1. **Zero Warnings & Strict AST Safety**: All targets enforce `-warnings-as-errors` and `swiftlint lint --strict` (zero `try!`, `as!`, or force-unwraps).
2. **Privacy & Secret Guardrails**: Never commit API keys, `.env` files, personal lexicon JSON files, or machine-specific paths (`gitleaks` runs automatically in `T0`).
3. **Pure Native macOS Performance**: Keep MainActor free of synchronous CoreAudio / Accessibility IPC blocking and stay within `StressAndPerformanceTests` latency & RSS memory budgets.
4. **Regression Test Discipline**: Every bug fix (`fix(...)`) modifying `Sources/` or `cloud/` must include a corresponding regression test in `Tests/TypeZeroTests/` (or `Tests/TypeZeroTests/Fixtures/golden_corpus.json`) or `cloud/tests/`.
