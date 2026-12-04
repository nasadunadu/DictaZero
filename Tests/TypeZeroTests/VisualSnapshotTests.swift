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
        #expect(refCG.width == cgImage.width && refCG.height == cgImage.height, "Snapshot '\(name)' dimensions changed")
        guard refCG.width == cgImage.width, refCG.height == cgImage.height else { return }

        let refBytes = try rasterizeRGBA(refCG)
        var matchingPixels = 0
        let totalPixels = cgImage.width * cgImage.height
        for idx in stride(from: 0, to: actualBytes.count, by: 4) {
            let dr = abs(Int(actualBytes[idx]) - Int(refBytes[idx]))
            let dg = abs(Int(actualBytes[idx + 1]) - Int(refBytes[idx + 1]))
            let db = abs(Int(actualBytes[idx + 2]) - Int(refBytes[idx + 2]))
            let da = abs(Int(actualBytes[idx + 3]) - Int(refBytes[idx + 3]))
            if max(max(dr, dg), max(db, da)) <= 6 {
                matchingPixels += 1
            }
        }
        let similarity = Double(matchingPixels) / Double(max(1, totalPixels))
        #expect(similarity >= minSimilarity, "Visual regression in '\(name)': similarity \(String(format: "%.4f", similarity)) < \(minSimilarity)")
    }

    private static func rasterizeRGBA(_ img: CGImage) throws -> [UInt8] {
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ok = buf.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress,
                  let ctx = CGContext(
                      data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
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
    private static func renderSwiftUICG(_ view: some View, width: CGFloat, height: CGFloat, isDark: Bool) -> CGImage? {
        _ = NSApplication.shared
        let hosting = NSHostingView(rootView: view.frame(width: width, height: height).environment(\.colorScheme, isDark ? .dark : .light))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let win = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        win.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        defer { win.orderOut(nil) }
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return nil }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        return rep.cgImage
    }

    @Test("KuroCat Calico & FishRig Puffer offscreen visual baselines")
    func desktopPetSnapshots() throws {
        let calico = try CatCoatCompiler.compileSkinSpec(from: CatPhotoDNA(
            name: "小花", breedBadge: "三花小猫", patternFamily: .calico, faceBlaze: .invertedV,
            blazeWidth: 0.58, chestBib: .fullBib, primaryFurHex: "#F6F2E9", secondaryFurHex: "#DC8E43", tertiaryFurHex: "#232227"
        ))
        let catCG = try #require(Self.renderPetCG { ctx in
            CatRenderer.draw(in: ctx, physics: CatPhysics(), showPermissionPill: false, isPreview: true, customSkinOverride: calico)
        })
        try SnapshotVerifier.verify(catCG, named: "kurocat_calico_preview")

        let fish = try FishCoatCompiler.compileSkinSpec(from: FishPhotoDNA.crossRiverPufferPreset)
        let fishCG = try #require(Self.renderPetCG(width: 380, height: 340) { ctx in
            let p = CatPhysics(); p.forceFishSimulation = true
            p.fishSwim.setTurnAngleSnapshot(bodyYawDeg: 18, tailYawDeg: 60, center: CGPoint(x: 186, y: 155))
            CatRenderer.draw(in: ctx, physics: p, showPermissionPill: false, isPreview: true, customSkinOverride: fish)
        })
        try SnapshotVerifier.verify(fishCG, named: "fishrig_puffer_3q_turn")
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

        state.selectedTab = .engines
        let enginesCG = try #require(Self.renderSwiftUICG(MainDashboardView(appState: state), width: 1120, height: 760, isDark: false))
        try SnapshotVerifier.verify(enginesCG, named: "dashboard_engines_1120x760_light", minSimilarity: 0.975)

        state.selectedTab = .style
        let styleCG = try #require(Self.renderSwiftUICG(MainDashboardView(appState: state), width: 1120, height: 760, isDark: true))
        try SnapshotVerifier.verify(styleCG, named: "dashboard_style_1120x760_dark", minSimilarity: 0.975)
    }
}
}
