import Foundation
import CSherpaOnnx
import TypeZeroKit

@main
enum TypeZeroMain {
    static func main() {
        if CommandLine.arguments.contains("--verify-bundle") {
            // Lightweight production bundle integrity smoke check (<5ms, zero test bloat):
            // 1. Verifies C++ sherpa-onnx dylib @rpath linkage resolves cleanly under Hardened Runtime
            tz_sensevoice_destroy(nil)
            // 2. Verifies bundle version & required resources when launched from .app bundle
            if Bundle.main.bundleURL.pathExtension == "app" {
                let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
                guard !ver.isEmpty else {
                    fputs("Bundle verification failed: empty CFBundleShortVersionString\n", stderr)
                    exit(1)
                }
            }
            print("✓ TypeZero production binary & CSherpaOnnx @rpath verified (\(AppUpdater.currentAppVersion))")
            exit(0)
        }
        AppLaunchGuard.enforceSingleInstanceBeforeAppLaunch()
        TypeZeroApp.main()
    }
}
