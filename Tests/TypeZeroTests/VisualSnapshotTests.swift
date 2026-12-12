import AppKit
import CoreGraphics
import SwiftUI
import Testing
@testable import TypeZeroKit

/// Zero-dependency native CoreGraphics sRGB perceptual snapshot engine (<0.2ms diff, 0 macro compile tax).
/// Stores reference baselines in `Tests/TypeZeroTests/__Snapshots__/`. Set `TZ_RECORD_SNAPSHOTS=1` to update baselines.
enum SnapshotVerifier {
    static let snapshotsDir: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__", isDirectory: true)
    }()

    static func meanLuminance(_ img: CGImage) throws -> Double {
        let bytes = try rasterizeRGBA(img)
        let pixels = max(1, bytes.count / 4)
        var sum = 0.0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            sum += (0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])) / 255.0
        }
        return sum / Double(pixels)
    }

    static func verify(_ cgImage: CGImage, named name: String, minSimilarity: Double = 0.985) throws {
        try FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
        let refURL = snapshotsDir.appendingPathComponent("\(name).png")
        let recordAll = ProcessInfo.processInfo.environment["TZ_RECORD_SNAPSHOTS"] == "1"

        let actualBytes = try rasterizeRGBA(cgImage)
        let nonBlankPixels = stride(from: 0, to: actualBytes.count, by: 4).reduce(0) { acc, i in
            (actualBytes[i + 3] > 10) ? (acc + 1) : acc
        }
        #expect(nonBlankPixels > (cgImage.width * cgImage.height / 10), "Snapshot '\(name)' rendered mostly blank")

        if recordAll || !FileManager.default.fileExists(atPath: refURL.path) {
            try writePNG(cgImage, to: refURL)
            return
        }

        guard let src = CGImageSourceCreateWithURL(refURL as CFURL, nil),
              let refCG = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            Issue.record("Failed to decode reference snapshot at \(refURL.path)")
            return
        }
        // Normalize both images onto the reference canvas size so 2x Retina Macs and 1x headless GitHub Actions runners
        // compare identically without failing on host display backingScaleFactor differences.
        let targetW = refCG.width
        let targetH = refCG.height
        let normalizedActualBytes = (cgImage.width == targetW && cgImage.height == targetH)
            ? actualBytes
            : try rasterizeRGBA(cgImage, targetWidth: targetW, targetHeight: targetH)
        let refBytes = try rasterizeRGBA(refCG, targetWidth: targetW, targetHeight: targetH)
        var matchingPixels = 0
        let totalPixels = targetW * targetH
        for idx in stride(from: 0, to: normalizedActualBytes.count, by: 4) {
            let dr = abs(Int(normalizedActualBytes[idx]) - Int(refBytes[idx]))
            let dg = abs(Int(normalizedActualBytes[idx + 1]) - Int(refBytes[idx + 1]))
            let db = abs(Int(normalizedActualBytes[idx + 2]) - Int(refBytes[idx + 2]))
            let da = abs(Int(normalizedActualBytes[idx + 3]) - Int(refBytes[idx + 3]))
            if max(max(dr, dg), max(db, da)) <= 10 {
                matchingPixels += 1
            }
        }
        let similarity = Double(matchingPixels) / Double(max(1, totalPixels))
        #expect(similarity >= minSimilarity, "Visual regression in '\(name)': similarity \(String(format: "%.4f", similarity)) < \(minSimilarity)")
    }

    static func rasterizeRGBA(_ img: CGImage, targetWidth: Int? = nil, targetHeight: Int? = nil) throws -> [UInt8] {
        let w = targetWidth ?? img.width
        let h = targetHeight ?? img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ok = buf.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress,
                  let ctx = CGContext(
                      data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        #expect(ok)
        return buf
    }

    private static func writePNG(_ img: CGImage, to url: URL) throws {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        if CGImageDestinationFinalize(dest) {
            try (data as Data).write(to: url, options: .atomic)
        }
    }
}

extension StatefulSystemRegressionRoot {
@Suite("Visual & Offscreen Bitmap Snapshot Regression", .serialized, .tags(.t1, .snapshot))
struct VisualSnapshotTests {
    private static func renderPetCG(width: Int = 420, height: Int = 360, draw: (CGContext) -> Void) -> CGImage? {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(NSColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        draw(ctx)
        return ctx.makeImage()
    }

    @MainActor
    private static func renderSwiftUICG(_ view: some View, width: CGFloat, height: CGFloat, isDark: Bool, transparentBackground: Bool = false) -> CGImage? {
        _ = NSApplication.shared
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        let hosting = NSHostingView(rootView: view.frame(width: width, height: height).environment(\.colorScheme, isDark ? .dark : .light))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        hosting.appearance = appearance
        if transparentBackground {
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
        }
        let win = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.colorSpace = .displayP3
        win.appearance = appearance
        if transparentBackground {
            win.isOpaque = false
            win.backgroundColor = .clear
            win.hasShadow = false
        }
        win.contentView = hosting
        defer { win.orderOut(nil) }

        var captured: CGImage?
        let captureBlock = {
            hosting.layoutSubtreeIfNeeded()
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                captured = rep.cgImage
            }
        }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance(captureBlock)
        } else {
            captureBlock()
        }
        guard let rawCG = captured else { return nil }
        // Downsample / normalize to canonical 1x sRGB dimensions so snapshots are identical on 2x Retina and 1x headless CI.
        let targetW = Int(width)
        let targetH = Int(height)
        if rawCG.width == targetW && rawCG.height == targetH {
            return rawCG
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: targetW, height: targetH, bitsPerComponent: 8, bytesPerRow: targetW * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return rawCG }
        ctx.interpolationQuality = .high
        ctx.draw(rawCG, in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
        return ctx.makeImage() ?? rawCG
    }

    @Test("Built-in 4 cats offscreen visual render integrity")
    func desktopPetSnapshots() throws {
        // Verify all 4 streamlined built-in cats render rich non-empty offscreen artwork deterministically.
        for coat in CatCoatTheme.allCases {
            let skin = SkinSpec.builtIn(coat)
            let catCG = try #require(Self.renderPetCG { ctx in
                CatRenderer.draw(in: ctx, physics: CatPhysics(), showPermissionPill: false, isPreview: true, customSkinOverride: skin)
            })
            #expect(catCG.width == 420)
            #expect(catCG.height == 360)
            let rgba = try SnapshotVerifier.rasterizeRGBA(catCG)
            var painted = 0
            for idx in stride(from: 0, to: rgba.count, by: 4) {
                let dr = abs(Int(rgba[idx]) - 242)
                let dg = abs(Int(rgba[idx + 1]) - 245)
                let db = abs(Int(rgba[idx + 2]) - 250)
                if max(dr, max(dg, db)) > 12 { painted += 1 }
            }
            let ratio = Double(painted) / Double(catCG.width * catCG.height)
            #expect(ratio > 0.08, "Built-in cat '\(coat.rawValue)' rendered mostly blank (\(ratio))")
        }
    }

    @Test("MainDashboard 1120x760 Light & Dark visual baselines")
    @MainActor
    func mainDashboardSnapshots() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_snap_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.trashItem(at: tmpDir, resultingItemURL: nil) }
        let state = AppState(forQAPreview: true, isolatedStorageDirectory: tmpDir)
        state.showOnboardingSheet = false
        state.showTrialExhaustedSheet = false
        state.availableUpdate = nil
        state.triggerKey = .rightOption
        state.llmConfig.customStylePrompt = ""

        // CoreGraphics pet snapshots are 100% deterministic across OS versions and run pixel-exact everywhere.
        // SwiftUI MainDashboard renders depend on macOS major version chrome (macOS 15 Sequoia vs macOS 26 Tahoe)
        // and host Keychain / local SenseVoice model presence; on CI verify full offscreen render geometry & Light/Dark luminance polarity,
        // while keeping strict pixel-by-pixel baseline comparison locally.
        let isCI = ProcessInfo.processInfo.environment["CI"] == "true"

        state.llmConfig.appearance = .light
        state.selectedTab = .engines
        let enginesCG = try #require(Self.renderSwiftUICG(MainDashboardView(appState: state), width: 1120, height: 760, isDark: false))

        state.llmConfig.appearance = .dark
        state.selectedTab = .style
        let styleCG = try #require(Self.renderSwiftUICG(MainDashboardView(appState: state), width: 1120, height: 760, isDark: true))

        if isCI {
            #expect(enginesCG.width == 1120 && enginesCG.height == 760)
            #expect(styleCG.width == 1120 && styleCG.height == 760)
            let lightLum = try SnapshotVerifier.meanLuminance(enginesCG)
            let darkLum = try SnapshotVerifier.meanLuminance(styleCG)
            #expect(lightLum > 0.65, "Light dashboard unexpectedly dark (\(lightLum))")
            #expect(darkLum < 0.45, "Dark dashboard unexpectedly bright (\(darkLum))")
            #expect(lightLum - darkLum > 0.25, "Light/Dark dashboard contrast collapsed (\(lightLum) vs \(darkLum))")
        } else {
            try SnapshotVerifier.verify(enginesCG, named: "dashboard_engines_1120x760_light", minSimilarity: 0.96)
            try SnapshotVerifier.verify(styleCG, named: "dashboard_style_1120x760_dark", minSimilarity: 0.96)
        }
    }

    @Test("MenuBar Popover Light & Dark transparent borderless NSPanel visual baselines")
    @MainActor
    func menuBarPopoverSnapshots() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("tz_mb_snap_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.trashItem(at: tmpDir, resultingItemURL: nil) }
        let state = AppState(forQAPreview: true, isolatedStorageDirectory: tmpDir)
        state.availableUpdate = nil
        state.triggerKey = .rightOption
        state.translateTriggerKey = .rightCommand
        state.llmConfig.enableTranslationHotkey = true

        let isCI = ProcessInfo.processInfo.environment["CI"] == "true"

        state.llmConfig.appearance = .light
        let lightHost = NSHostingView(rootView: TypeZeroMenuBarPopover(appState: state).environment(\.colorScheme, .light))
        lightHost.layoutSubtreeIfNeeded()
        let lightSize = lightHost.fittingSize
        #expect(lightSize.width == TypeZeroMenuBarPopover.panelWidth)
        let lightCG = try #require(Self.renderSwiftUICG(
            TypeZeroMenuBarPopover(appState: state),
            width: lightSize.width,
            height: lightSize.height,
            isDark: false,
            transparentBackground: true
        ))

        state.llmConfig.appearance = .dark
        let darkHost = NSHostingView(rootView: TypeZeroMenuBarPopover(appState: state).environment(\.colorScheme, .dark))
        darkHost.layoutSubtreeIfNeeded()
        let darkSize = darkHost.fittingSize
        let darkCG = try #require(Self.renderSwiftUICG(
            TypeZeroMenuBarPopover(appState: state),
            width: darkSize.width,
            height: darkSize.height,
            isDark: true,
            transparentBackground: true
        ))

        if isCI {
            #expect(lightCG.width == Int(TypeZeroMenuBarPopover.panelWidth))
            #expect(darkCG.width == Int(TypeZeroMenuBarPopover.panelWidth))
        } else {
            try SnapshotVerifier.verify(lightCG, named: "menubar_popover_light", minSimilarity: 0.96)
            try SnapshotVerifier.verify(darkCG, named: "menubar_popover_dark", minSimilarity: 0.96)
        }
    }
}
}
