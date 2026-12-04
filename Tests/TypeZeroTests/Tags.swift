import Foundation
import Testing
@testable import TypeZeroKit

/// Universal 4-Tier & 6-Dimension Regression Tags (Reusable across Swift 6 projects)
extension Tag {
    // Execution Tiers (T0..T3)
    @Tag static var t0: Self
    @Tag static var t1: Self
    @Tag static var t2: Self
    @Tag static var t3: Self

    // 6 Core Quality Dimensions
    @Tag static var error: Self
    @Tag static var flow: Self
    @Tag static var boundary: Self
    @Tag static var stress: Self
    @Tag static var snapshot: Self
    @Tag static var release: Self
}

/// Top-level serialized container for suites that touch AppKit `NSWindow`, `CatRenderer` static cache counters, or `KeychainHelper` cache.
@Suite("TypeZero Stateful & System Integration Regression", .serialized)
struct StatefulSystemRegressionRoot {}

extension StatefulSystemRegressionRoot {
    @Suite("Historical Core Parity Baseline (v0.4.0 – v0.6.17)", .serialized, .tags(.t1, .flow))
    struct LegacyCoreParityTests {
        @Test("All 47 historical regression sections pass with zero regressions", .timeLimit(.minutes(1)))
        @MainActor
        func runAllHistoricalInvariants() {
            let code = SelfTestSuite.runAll()
            #expect(code == 0, "Legacy SelfTestSuite baseline failed with exit code \(code)")
        }

        @Test(
            "Live Dual-ASR Hardware & Cloud Smoke Benchmark (T3 Gate)",
            .tags(.t3, .release),
            .enabled(if: ProcessInfo.processInfo.environment["TZ_RUN_LIVE_ASR_SMOKE"] == "1")
        )
        @MainActor
        func liveDualASRSmoke() {
            let code = SelfTestSuite.runDualASRSmokeBenchmark()
            #expect(code == 0)
        }
    }
}
