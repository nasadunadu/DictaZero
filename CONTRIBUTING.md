# Contributing to TypeZero

- **Prerequisites**: macOS 14.0+ (`arm64`), Xcode 16+ / Swift 6, optional QA CLIs (`brew install swiftlint gitleaks shellcheck lychee just`).
- **Bootstrap**: `./scripts/setup-vendor.sh`
- **Verify**: `just qa` (auto-routes `T0`–`T2` static lint, Swift Testing, Golden Corpus, Snapshots & Cloud tests; see `Justfile`).
- **Build `.app`**: `./scripts/build-app.sh`

All compiler warning, AST safety, secret-scanning, version-sync, and bugfix regression-test rules are enforced automatically by `Package.swift`, `.swiftlint.yml`, `scripts/qa-lint.sh`, and CI.
