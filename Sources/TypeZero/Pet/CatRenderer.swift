import Foundation
import CoreGraphics
import AppKit

enum CatHitZone {
    case none
    case head
    case body
    case permissionPill
}

enum CatRenderer {
    static let catBlack = NSColor(calibratedRed: 0.085, green: 0.085, blue: 0.095, alpha: 1.0)
    private static let blackOutlineWidth: CGFloat = 1.8
    private static let blackOutlineColor = NSColor(calibratedWhite: 1.0, alpha: 0.96)
    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private static let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static func usesSRGB(_ skin: SkinSpec) -> Bool { !skin.builtIn && skin.author != "KuroCat" }
    private static func skinColorSpace(_ skin: SkinSpec) -> CGColorSpace { usesSRGB(skin) ? srgbColorSpace : rgbColorSpace }
    private static func sc(_ c: SkinColor, _ skin: SkinSpec) -> NSColor { usesSRGB(skin) ? c.srgbNS : c.ns }
    private static func sc(_ c: SkinColor, _ alpha: CGFloat, _ skin: SkinSpec) -> NSColor { c.withAlpha(alpha, srgb: usesSRGB(skin)) }

    private static let hazelRingColors: [CGColor] = (0...24).map { i in
        let t = CGFloat(i) / 24.0
        let mix = t * t * (3.0 - 2.0 * t)
        return NSColor(calibratedRed: (218.0 - 77.0 * mix) / 255.0,
                       green: (178.0 - 33.0 * mix) / 255.0,
                       blue: (87.0 + 41.0 * mix) / 255.0,
                       alpha: 1.0).cgColor
    }

    private static let siameseIrisGradient: CGGradient? = {
        let cols = [
            NSColor(calibratedRed: 0.56, green: 0.77, blue: 0.90, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.71, green: 0.87, blue: 0.96, alpha: 1.0).cgColor,
            NSColor(calibratedRed: 0.86, green: 0.945, blue: 0.99, alpha: 1.0).cgColor
        ] as CFArray
        return CGGradient(colorsSpace: rgbColorSpace, colors: cols, locations: [0.0, 0.55, 1.0])
    }()

    private static let radialGlowMask: CGImage? = {
        let size = 128
        var pixels = [UInt8](repeating: 0, count: size * size)
        let center = CGFloat(size - 1) * 0.5
        let invR = 1.0 / (CGFloat(size) * 0.5)
        for y in 0..<size {
            let dy = (CGFloat(y) - center) * invR
            for x in 0..<size {
                let dx = (CGFloat(x) - center) * invR
                let dist = sqrt(dx * dx + dy * dy)
                let a = max(0.0, min(1.0, 1.0 - dist))
                pixels[y * size + x] = UInt8((a * 255.0).rounded())
            }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.alphaOnly.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }()

    static func marqueeSteps(asleep: Bool) -> Int {
        asleep ? 24 : 48
    }

    static func marqueeBucket(phase: CGFloat, asleep: Bool) -> Int {
        let steps = marqueeSteps(asleep: asleep)
        var p = phase.truncatingRemainder(dividingBy: 1.0)
        if p < 0 { p += 1.0 }
        return Int((p * CGFloat(steps)).rounded()) % steps
    }

    private static func rgb(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(calibratedRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    private static func isClassicBlack(_ skin: SkinSpec) -> Bool {
        skin.builtIn && skin.id == "builtin:0"
    }

    private static func isClassicBlackRim(_ skin: SkinSpec) -> Bool {
        skin.id == "builtin:0" || (!skin.colorpoint && skin.palette.outline == nil && !skin.idleLegsTinted && skin.marks.isEmpty && skin.regions.isEmpty && skin.palette.body.luminance < 0.12)
    }

    private static func usesPatternedMuzzle(_ skin: SkinSpec) -> Bool {
        guard skin.palette.nose == nil && skin.palette.mouth == nil else { return false }
        if skin.builtIn { return skin.id == "builtin:2" || skin.id == "builtin:3" }
        return skin.author == "KuroCat" && skin.palette.belly != nil && !skin.marks.isEmpty && !skin.idleLegsTinted
    }

    private static func isMilkMark(_ mark: SkinMark) -> Bool {
        abs(mark.color.r - 242.0 / 255.0) < 0.01 && abs(mark.color.g - 238.0 / 255.0) < 0.01 && abs(mark.color.b - 228.0 / 255.0) < 0.01
    }

    private static func usesStarterMilkSurface(_ skin: SkinSpec, _ mark: SkinMark) -> Bool {
        (skin.builtIn || skin.author == "KuroCat") && isMilkMark(mark)
    }

    private static func shouldSkipJawHeadClip(_ mark: SkinMark) -> Bool {
        mark.clipToBib || (mark.space == .head && !mark.stroke && isMilkMark(mark) && mark.points.contains { abs($0.x) > 46 })
    }

    static let permissionPillRect = CGRect(x: 92, y: 294, width: 176, height: 22)
    static let editRotateHandle = CGPoint(x: 180, y: 12)
    static let editCorners: [CGPoint] = [
        CGPoint(x: 10, y: 26),   // 0: top-left
        CGPoint(x: 350, y: 26),  // 1: top-right
        CGPoint(x: 10, y: 310),  // 2: bottom-left
        CGPoint(x: 350, y: 310)  // 3: bottom-right
    ]

    /// Maps a point in unflipped, unrotated 360x320 canvas coordinates into cat-local coordinates.
    static func canvasPointToCatSpace(_ p: CGPoint, flipped: Bool, rotationDeg: CGFloat) -> CGPoint {
        var x = p.x
        var y = p.y
        if abs(rotationDeg) > 0.05 {
            let rad = rotationDeg * .pi / 180.0
            let fitScale = 1.0 - abs(sin(rad)) * 0.14
            let dx = x - 180.0
            let dy = y - 160.0
            let c = cos(-rad), s = sin(-rad)
            x = 180.0 + (dx * c - dy * s) / fitScale
            y = 160.0 + (dx * s + dy * c) / fitScale
        }
        if flipped {
            x = CatPhysics.canvasSize.width - x
        }
        return CGPoint(x: x, y: y)
    }

    /// Inverse of `canvasPointToCatSpace`, returning the lifted scruff-pinch anchor in 360x320 canvas coordinates.
    static func scruffPinchCanvasPoint(skin: SkinSpec, flipped: Bool, rotationDeg: CGFloat) -> CGPoint {
        var x: CGFloat = 180.0
        var y: CGFloat
        let hs = skin.shape.headScale
        let bd = build(skin)
        y = 82.0 + (hs - 1.0) * 6.0 + bd.crownBaseY * hs - 6.2 * hs
        if flipped {
            x = CatPhysics.canvasSize.width - x
        }
        if abs(rotationDeg) > 0.05 {
            let rad = rotationDeg * .pi / 180.0
            let fitScale = 1.0 - abs(sin(rad)) * 0.14
            let dx = (x - 180.0) * fitScale
            let dy = (y - 160.0) * fitScale
            let c = cos(rad), s = sin(rad)
            x = 180.0 + dx * c - dy * s
            y = 160.0 + dx * s + dy * c
        }
        return CGPoint(x: x, y: y)
    }

    /// Edit-mode hit test in unflipped 360x320 canvas coordinates:
    /// 0..3 = corner resize handles, 20 = top rotation/direction handle, 12 = inside edit box, -1 = outside.
    static func hitTestEditOverlay(point p: CGPoint) -> Int {
        if hypot(p.x - editRotateHandle.x, p.y - editRotateHandle.y) <= 14.0 { return 20 }
        for (idx, c) in editCorners.enumerated() {
            if hypot(p.x - c.x, p.y - c.y) <= 18.0 { return idx }
        }
        if CGRect(x: 6, y: 22, width: 348, height: 292).contains(p) { return 12 }
        return -1
    }

    /// Base skeleton per SkinBuild; SkinShape multipliers are applied on top (all exact no-ops at 1).
    private struct Build {
        let headLift: CGFloat
        let cheekHalfW, crownCtrlW, crownBaseY, cheekY, cheekCtrlTopY, neckPinchX, neckCtrlY: CGFloat
        let hipHalfW, waistCtrlW, waistCtrlY, botOuterW, botInnerW, botHalfW: CGFloat
        let earFold, earLen, earInX, earInY, earOutX, earOutY, earTipX, earTipY, earTipSpread: CGFloat
        let tailWidth: CGFloat
        let hindLeftX, hindW, hindRightX, hindLeftY, hindLeftH, hindStaggerY, hindStaggerH: CGFloat
        let idleTopDY, idleTopX, idleBotX, shoulderX, limbStartW, limbEndW: CGFloat
        let sleekEyes: Bool
    }
    private static let standardBuild = Build(
        headLift: 0,
        cheekHalfW: 42.5, crownCtrlW: 26.0, crownBaseY: -30.0, cheekY: 5.0, cheekCtrlTopY: -14.0, neckPinchX: 2.5, neckCtrlY: 24.0,
        hipHalfW: 49.0, waistCtrlW: 51.5, waistCtrlY: -48.0, botOuterW: 47.0, botInnerW: 36.0, botHalfW: 24.0,
        earFold: 0.06, earLen: 32.0, earInX: 9.0, earInY: -16.0, earOutX: 35.0, earOutY: -5.0, earTipX: 24.5, earTipY: -20.0, earTipSpread: 3.8,
        tailWidth: 11.0,
        hindLeftX: -35.0, hindW: 17.0, hindRightX: 18.0, hindLeftY: 3.0, hindLeftH: 11.0, hindStaggerY: 4.5, hindStaggerH: 12.5,
        idleTopDY: 30, idleTopX: 18.0, idleBotX: 16.0, shoulderX: 20.0, limbStartW: 19.0, limbEndW: 13.5,
        sleekEyes: false)
    private static let sleekBuild = Build(
        headLift: -3.0,
        cheekHalfW: 42.5, crownCtrlW: 25.0, crownBaseY: -29.5, cheekY: 6.5, cheekCtrlTopY: -13.0, neckPinchX: 6.5, neckCtrlY: 27.5,
        hipHalfW: 44.5, waistCtrlW: 41.0, waistCtrlY: -50.0, botOuterW: 42.0, botInnerW: 32.0, botHalfW: 22.0,
        earFold: 0.14, earLen: 29.5, earInX: 10.0, earInY: -16.5, earOutX: 35.5, earOutY: -4.5, earTipX: 25.0, earTipY: -18.5, earTipSpread: 4.2,
        tailWidth: 9.5,
        hindLeftX: -31.0, hindW: 15.5, hindRightX: 15.5, hindLeftY: 3.5, hindLeftH: 12.0, hindStaggerY: 4.5, hindStaggerH: 12.5,
        idleTopDY: 31, idleTopX: 16.5, idleBotX: 15.0, shoulderX: 18.5, limbStartW: 17.0, limbEndW: 12.5,
        sleekEyes: true)
    private static func build(_ skin: SkinSpec) -> Build { skin.shape.build == .sleek ? sleekBuild : standardBuild }

    /// Scale v around c by k; returns v untouched when k == 1 so default shapes stay bit-identical.
    private static func around(_ v: CGFloat, _ c: CGFloat, _ k: CGFloat) -> CGFloat { k == 1 ? v : c + (v - c) * k }

    /// Hit test in 360x320 logical canvas coordinates for smart click-through & petting.
    static func hitTest(point p: CGPoint, physics: CatPhysics, showPermissionPill: Bool) -> CatHitZone {
        if showPermissionPill && permissionPillRect.insetBy(dx: -4, dy: -4).contains(p) {
            return .permissionPill
        }

        let skin = CatSettings.shared.activeSkin

        let shape = skin.shape
        let cx = CatPhysics.seatAnchor.x + physics.bodyShiftX.value
        let breath = physics.breathingOffset
        let headLift: CGFloat = build(skin).headLift
        let headCenter = CGPoint(x: cx + physics.bodyTilt.value * 42, y: 124 + headLift + physics.headOffsetY.value + breath)

        // Head hit ellipse (strictly on the cat's head — never overlaps keyboard); follows head size + cheeks.
        let hdx = (p.x - headCenter.x) / (44.0 * shape.headScale * shape.cheekFullness)
        let hdy = (p.y - headCenter.y) / (38.0 * shape.headScale)
        if hdx * hdx + hdy * hdy <= 1.0 {
            return .head
        }

        // Torso + keyboard area hit check (follows body width)
        let bdx = (p.x - cx) / (58.0 * shape.bodyWidth)
        let bdy = (p.y - 196.0) / 56.0
        if bdx * bdx + bdy * bdy <= 1.0 {
            return .body
        }

        // Mini keyboard & mouse area (allows dragging by grabbing keyboard too)
        let kbRect = CGRect(x: 58, y: 232, width: 236, height: 64)
        if kbRect.contains(p) {
            return .body
        }

        return .none
    }

    static func canSplitLayers(physics: CatPhysics, skin: SkinSpec) -> Bool {
        physics.scruffDrag.value <= 0.005
    }

    /// Backdrop only (optional green screen + mouse/tablet + keyboard) for split-layer marquee caching.
    static func drawBackdrop(in ctx: CGContext, physics: CatPhysics, isPreview: Bool = false) {
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let settings = CatSettings.shared
        if !isPreview && settings.obsCaptureMode == 2 {
            ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 1.0, blue: 0.0, alpha: 1.0).cgColor)
            ctx.fill(CGRect(origin: .zero, size: CatPhysics.canvasSize))
        }
        let flipped = isPreview ? false : settings.flipHorizontal
        let rotationDeg: CGFloat = isPreview ? 0.0 : settings.rotationDeg
        let hasCanvasTransform = flipped || abs(rotationDeg) > 0.05
        if hasCanvasTransform {
            applyCanvasTransform(in: ctx, flipped: flipped, rotationDeg: rotationDeg)
        }
        let kbSkin = settings.activeKeyboardSkin
        drawMouse(in: ctx, physics: physics, kbSkin: kbSkin)
        drawKeyboard(in: ctx, physics: physics, kbSkin: kbSkin, eyeTheme: settings.eyeTheme,
                     showLegends: settings.showKeyLegends, flipped: flipped, marquee: settings.keyboardMarquee)
        ctx.restoreGState()
    }

    /// Foreground cat + floating badges + sparkles (for split-layer marquee caching).
    static func drawForeground(in ctx: CGContext, physics: CatPhysics, isPreview: Bool = false) {
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let settings = CatSettings.shared
        let flipped = isPreview ? false : settings.flipHorizontal
        let rotationDeg: CGFloat = isPreview ? 0.0 : settings.rotationDeg
        let hasCanvasTransform = flipped || abs(rotationDeg) > 0.05
        if hasCanvasTransform {
            applyCanvasTransform(in: ctx, flipped: flipped, rotationDeg: rotationDeg)
        }
        drawStandardCatAndEffects(in: ctx, physics: physics, skin: settings.activeSkin,
                                  eyeTheme: settings.eyeTheme, keyboardTheme: settings.keyboardTheme,
                                  whiteOutline: settings.whiteOutline,
                                  flipped: flipped,
                                  overrideSkinIris: settings.overrideSkinIris)
        ctx.restoreGState()
    }

    static func drawOverlays(in ctx: CGContext, showPermissionPill: Bool,
                             permissionPillText: String = "点击开启全局/游戏键盘监听 🔑",
                             isPreview: Bool = false) {
        let settings = CatSettings.shared
        let flipped = isPreview ? false : settings.flipHorizontal
        let rotationDeg: CGFloat = isPreview ? 0.0 : settings.rotationDeg
        let showEdit = !isPreview && settings.isEditMode && !seatedOnlyPass
        if showEdit {
            drawEditOverlay(in: ctx, isEnglish: settings.isEnglish, scale: settings.scale, rotationDeg: rotationDeg, flipped: flipped)
        }
        if showPermissionPill {
            drawPermissionPill(in: ctx, text: permissionPillText)
        }
    }

    private static func applyCanvasTransform(in ctx: CGContext, flipped: Bool, rotationDeg: CGFloat) {
        if abs(rotationDeg) > 0.05 {
            let rad = rotationDeg * .pi / 180.0
            let fitScale = 1.0 - abs(sin(rad)) * 0.14
            ctx.translateBy(x: 180.0, y: 160.0)
            ctx.rotate(by: rad)
            ctx.scaleBy(x: fitScale, y: fitScale)
            ctx.translateBy(x: -180.0, y: -160.0)
        }
        if flipped {
            ctx.translateBy(x: CatPhysics.canvasSize.width, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
    }

    /// Main 60fps draw routine in flipped 360x320 logical coordinate space.
    /// True while draw() re-enters itself to paint the seated pose underneath a fading scruff-lift pose.
    private static var seatedOnlyPass = false

    static func draw(in ctx: CGContext, physics: CatPhysics, showPermissionPill: Bool,
                     permissionPillText: String = "点击开启全局/游戏键盘监听 🔑",
                     isPreview: Bool = false,
                     customSkinOverride: SkinSpec? = nil) {
        let settings = CatSettings.shared
        let prevOverride = settings.previewSkinOverride
        let prevIrisOverride = settings.overrideSkinIris
        if let customSkinOverride {
            settings.previewSkinOverride = customSkinOverride
            settings.overrideSkinIris = false
        }
        defer {
            if customSkinOverride != nil {
                settings.previewSkinOverride = prevOverride
                settings.overrideSkinIris = prevIrisOverride
            }
        }
        ctx.saveGState()
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        if !isPreview && settings.obsCaptureMode == 2 {
            ctx.setFillColor(NSColor(calibratedRed: 0.0, green: 1.0, blue: 0.0, alpha: 1.0).cgColor)
            ctx.fill(CGRect(origin: .zero, size: CatPhysics.canvasSize))
        }
        let flipped = isPreview ? false : settings.flipHorizontal
        let rotationDeg: CGFloat = isPreview ? 0.0 : settings.rotationDeg
        let showEdit = !isPreview && settings.isEditMode
        let hasCanvasTransform = flipped || abs(rotationDeg) > 0.05
        if hasCanvasTransform {
            ctx.saveGState()
            applyCanvasTransform(in: ctx, flipped: flipped, rotationDeg: rotationDeg)
        }
        let skin = settings.activeSkin
        let scruff = max(0, min(1, physics.scruffDrag.value))
        let kbSkin = settings.activeKeyboardSkin

        // Universal Scruff-Lifted Drag Pose (ALL non-Douni cat skins keep their own authentic KuroCat face/head/ears/markings in front,
        // carrying their keyboard & mouse/tablet+stylus cleanly with 2D pendulum inertia!)
        if scruff > 0.005 {
            drawNativeScruffDragCat(in: ctx, physics: physics, skin: skin, eyeTheme: settings.eyeTheme, lift: scruff,
                                    kbSkin: kbSkin, keyboardTheme: settings.keyboardTheme,
                                    showKeyLegends: settings.showKeyLegends, flipped: flipped,
                                    keyboardMarquee: settings.keyboardMarquee,
                                    overrideSkinIris: settings.overrideSkinIris)
            if !physics.floatingKeycaps.isEmpty {
                drawFloatingKeycaps(in: ctx, physics: physics, flipped: flipped)
            }
            if hasCanvasTransform { ctx.restoreGState() }
            if showEdit {
                drawEditOverlay(in: ctx, isEnglish: settings.isEnglish, scale: settings.scale, rotationDeg: rotationDeg, flipped: flipped)
            }
            if showPermissionPill {
                drawPermissionPill(in: ctx, text: permissionPillText)
            }
            ctx.restoreGState()
            return
        }

        // 1:1 Authentic Clack-Clack 10.58s Forehead-Butting Shift Handover Behind KuroCat's Desk!
        if let hf = physics.clackSim.currentHandoverFrame, !isPreview {
            ClackRenderer.drawHandoverBackOnKuroDesk(
                in: ctx,
                frame: hf,
                livePose: physics.clackSim.pose,
                whiteOutline: settings.whiteOutline
            )
            drawMouse(in: ctx, physics: physics, kbSkin: kbSkin)
            drawKeyboard(
                in: ctx,
                physics: physics,
                kbSkin: kbSkin,
                eyeTheme: settings.eyeTheme,
                showLegends: settings.showKeyLegends,
                flipped: flipped,
                marquee: settings.keyboardMarquee
            )
            ClackRenderer.drawHandoverFrontOnKuroDesk(
                in: ctx,
                frame: hf,
                livePose: physics.clackSim.pose,
                whiteOutline: settings.whiteOutline
            )
            if hasCanvasTransform { ctx.restoreGState() }
            if showEdit {
                drawEditOverlay(in: ctx, isEnglish: settings.isEnglish, scale: settings.scale, rotationDeg: rotationDeg, flipped: flipped)
            }
            if showPermissionPill {
                drawPermissionPill(in: ctx, text: permissionPillText)
            }
            ctx.restoreGState()
            return
        }

        // 1. Mini White Mouse
        drawMouse(in: ctx, physics: physics, kbSkin: kbSkin)

        // 2. Mini Angled 65% Mechanical Keyboard + Dynamic Keycap Glow
        drawKeyboard(in: ctx, physics: physics, kbSkin: kbSkin, eyeTheme: settings.eyeTheme, showLegends: settings.showKeyLegends, flipped: flipped, marquee: settings.keyboardMarquee)

        drawStandardCatAndEffects(in: ctx, physics: physics, skin: skin,
                                  eyeTheme: settings.eyeTheme, keyboardTheme: settings.keyboardTheme,
                                  whiteOutline: settings.whiteOutline,
                                  flipped: flipped,
                                  overrideSkinIris: settings.overrideSkinIris)

        if physics.isDictationListening && !isPreview {
            ShiftHandoverRenderer.drawCloudVoiceAura(in: ctx, physics: physics, skin: skin)
        }

        if hasCanvasTransform {
            ctx.restoreGState()
        }

        // 10. Clean Transparent Resize & Rotation Edit Box (no blue tint, no flip/done buttons)
        if showEdit {
            drawEditOverlay(in: ctx, isEnglish: settings.isEnglish, scale: settings.scale, rotationDeg: rotationDeg, flipped: flipped)
        }

        // 11. Optional non-intrusive Permission Pill if global monitoring not yet granted
        if showPermissionPill {
            drawPermissionPill(in: ctx, text: permissionPillText)
        }

        ctx.restoreGState()
    }

    private static func drawStandardCatAndEffects(in ctx: CGContext, physics: CatPhysics,
                                                  skin: SkinSpec, eyeTheme: EyeColorTheme,
                                                  keyboardTheme: KeyboardTheme, whiteOutline: Bool,
                                                  flipped: Bool = false,
                                                  overrideSkinIris: Bool = false) {
        let breath = physics.breathingOffset
        let scruff = max(0, min(1, physics.scruffDrag.value))
        let lie = max(0, min(1, physics.lieIntensity.value))
        let dizzy = max(0, min(1, physics.dizzyIntensity.value))
        let lieS = lie * lie * (3.0 - 2.0 * lie)
        let dizzyFallRaw = max(0, min(1, (dizzy - 0.50) / 0.50))
        let dizzyFall = dizzyFallRaw * dizzyFallRaw * (3.0 - 2.0 * dizzyFallRaw)
        let preWobble = max(0, min(1, (dizzy - 0.12) / 0.38)) * (1.0 - dizzyFall)
        let seatX = CatPhysics.seatAnchor.x + physics.bodyShiftX.value
        let seatY = CatPhysics.seatAnchor.y - scruff * 22.0 + lieS * 10.0

        // Rigid-body wobble (pre-dizzy) -> natural sideways collapse onto the keyboard (dizzy >= 0.5)
        let fallAngle: CGFloat = -dizzyFall * 1.46 + sin(physics.time * 9.5) * 0.16 * preWobble
        let fallShiftX: CGFloat = dizzyFall * 56.0
        let fallShiftY: CGFloat = dizzyFall * 20.0
        let baseHead = headPosition(physics, skin: skin)
        let sharedSleepHead = ["builtin:0", "builtin:1", "builtin:2", "builtin:3"].contains(skin.id)
            ? (standardBuild.headLift - build(skin).headLift) * lieS : 0
        let localHeadCenter = CGPoint(x: baseHead.x - lieS * 4.0, y: baseHead.y + lieS * 60.0 + sharedSleepHead)
        let tailInFront = (physics.tailTyping.value > 0.05) || (lieS >= 0.45)

        ctx.saveGState()
        if dizzy > 0.01 {
            ctx.translateBy(x: seatX + fallShiftX, y: seatY + fallShiftY)
            ctx.rotate(by: fallAngle)
            ctx.translateBy(x: -seatX, y: -seatY)
        }

        let showWhiteOutline = whiteOutline
        // Pass 1: optional unified sticker-style outer white outline for ALL cat skins
        if showWhiteOutline {
            // Outline connected parts before any fills so the tail root and reaching shoulders have no white seam.
            drawTail(in: ctx, seatX: seatX, seatY: seatY, physics: physics, skin: skin, outlineOnly: true)
            drawEarsLayer(in: ctx, center: localHeadCenter, physics: physics, skin: skin, outlineOnly: true)
            drawUnifiedSilhouette(
                in: ctx,
                seatX: seatX,
                seatY: seatY,
                headCenter: localHeadCenter,
                breath: breath,
                physics: physics,
                skin: skin,
                outlineOnly: true
            )
            if physics.hindFootActive.value > 0.03 {
                drawHindFoot(in: ctx, seatX: seatX, seatY: seatY, physics: physics, skin: skin, outlineOnly: true)
            }
            drawFrontPaws(in: ctx, seatX: seatX, seatY: seatY, breath: breath, physics: physics, skin: skin, outlineOnly: true)
        }

        if !tailInFront {
            drawTail(in: ctx, seatX: seatX, seatY: seatY, physics: physics, skin: skin)
        }

        // 4. 3D-Projected Ears (behind crown silhouette so seal-point ears emerge cleanly from cream skull!)
        drawEarsLayer(in: ctx, center: localHeadCenter, physics: physics, skin: skin)

        // 5. Unified C1-Continuous Head + Neck + Pear Torso Silhouette (+ regions, colour-point mask, marks)
        drawUnifiedSilhouette(
            in: ctx,
            seatX: seatX,
            seatY: seatY,
            headCenter: localHeadCenter,
            breath: breath,
            physics: physics,
            skin: skin
        )

        // 6. Hind Foot (3rd simultaneous key easter egg!)
        if physics.hindFootActive.value > 0.03 {
            drawHindFoot(in: ctx, seatX: seatX, seatY: seatY, physics: physics, skin: skin)
        }

        // 7. Front Arms / Paws (over torso & keyboard/mouse with crisp separation outlines / colour-point socks!)
        drawFrontPaws(in: ctx, seatX: seatX, seatY: seatY, breath: breath, physics: physics, skin: skin)

        // 8. 2.5D Turning Head Features: Luminous Eyes & Whiskers (+ optional nose/mouth)
        drawHeadFeatures(in: ctx, center: localHeadCenter, physics: physics, eyeTheme: eyeTheme, skin: skin,
                         overrideSkinIris: overrideSkinIris)

        // 8c. Auto-worn 2.5D headphones & floating music notes when listening to music/media
        if physics.musicIntensity > 0.01 {
            drawMusicHeadphones(in: ctx, center: localHeadCenter, physics: physics, eyeTheme: eyeTheme, skin: skin)
        }

        if tailInFront {
            drawTail(in: ctx, seatX: seatX, seatY: seatY, physics: physics, skin: skin)
        }

        ctx.restoreGState()

        // Upright orbiting golden dizzy stars floating right above the head (appear FIRST before falling!)
        if dizzy > 0.10 {
            let relX = localHeadCenter.x - seatX
            let relY = localHeadCenter.y - seatY
            let worldHeadX = seatX + fallShiftX + relX * cos(fallAngle) - relY * sin(fallAngle)
            let worldHeadY = seatY + fallShiftY + relX * sin(fallAngle) + relY * cos(fallAngle)
            let dAlpha = min(1.0, (dizzy - 0.10) / 0.22)
            let starLift: CGFloat = 42.0 + dizzyFall * 10.0
            ctx.saveGState()
            ctx.translateBy(x: worldHeadX, y: worldHeadY - starLift)
            for i in 0..<3 {
                let ang = physics.dizzyPhase * 0.85 + CGFloat(i) * (.pi * 2.0 / 3.0)
                let sx = cos(ang) * 26.0
                let sy = sin(ang) * 6.5
                let r: CGFloat = 4.4 * (0.75 + 0.25 * sin(ang))
                ctx.saveGState()
                ctx.translateBy(x: sx, y: sy)
                ctx.rotate(by: physics.dizzyPhase + CGFloat(i))
                ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.22, alpha: 0.96 * dAlpha).cgColor)
                let star = CGMutablePath()
                for k in 0..<8 {
                    let rad = (k % 2 == 0) ? r : r * 0.42
                    let a = CGFloat(k) * .pi * 0.25
                    let pt = CGPoint(x: cos(a) * rad, y: sin(a) * rad)
                    if k == 0 { star.move(to: pt) } else { star.addLine(to: pt) }
                }
                star.closeSubpath()
                ctx.addPath(star)
                ctx.fillPath()
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }

        // 8. Floating Mechanical Keycap Badges (keyboard + mouse clicks)
        if !physics.floatingKeycaps.isEmpty && !seatedOnlyPass {
            drawFloatingKeycaps(in: ctx, physics: physics, flipped: flipped)
        }

        // 9. Subtle Petting Sparkles / Sleep Z
        if !physics.sparkles.isEmpty {
            drawSparkles(in: ctx, physics: physics, eyeTheme: eyeTheme, flipped: flipped)
        }
    }

    static func drawEditOverlay(in ctx: CGContext, isEnglish: Bool, scale: CGFloat, rotationDeg: CGFloat = 0, flipped: Bool = false) {
        _ = isEnglish
        ctx.saveGState()
        let boxRect = CGRect(x: 10, y: 26, width: 340, height: 284)
        let boxPath = CGPath(roundedRect: boxRect, cornerWidth: 12, cornerHeight: 12, transform: nil)

        // Clean transparent dashed border ONLY (zero blue tint fill, zero cluttered pill buttons!)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.20, green: 0.62, blue: 1.0, alpha: 0.90).cgColor)
        ctx.setLineWidth(1.6)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.addPath(boxPath)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        // 4 corner resize handles
        for c in editCorners {
            let r: CGFloat = 6.0
            let hRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: hRect)
            ctx.setStrokeColor(NSColor(calibratedRed: 0.14, green: 0.52, blue: 0.96, alpha: 1.0).cgColor)
            ctx.setLineWidth(1.9)
            ctx.strokeEllipse(in: hRect)
        }

        // Top-center direction/rotation handle (drag to rotate freely, single-click to mirror-flip, double-click to reset 0°)
        let rh = editRotateHandle
        ctx.setStrokeColor(NSColor(calibratedRed: 0.14, green: 0.52, blue: 0.96, alpha: 0.92).cgColor)
        ctx.setLineWidth(1.6)
        ctx.move(to: CGPoint(x: rh.x, y: boxRect.minY))
        ctx.addLine(to: CGPoint(x: rh.x, y: rh.y + 7.5))
        ctx.strokePath()

        let rr: CGFloat = 8.0
        let rRect = CGRect(x: rh.x - rr, y: rh.y - rr, width: rr * 2, height: rr * 2)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: rRect)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.14, green: 0.52, blue: 0.96, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.9)
        ctx.strokeEllipse(in: rRect)

        // Crisp circular rotation arrow inside handle
        ctx.setStrokeColor(NSColor(calibratedRed: 0.14, green: 0.52, blue: 0.96, alpha: 1.0).cgColor)
        ctx.setLineWidth(1.4)
        ctx.setLineCap(.round)
        ctx.addArc(center: rh, radius: 4.1, startAngle: -.pi * 0.72, endAngle: .pi * 0.78, clockwise: false)
        ctx.strokePath()
        let ax = rh.x + cos(-.pi * 0.72) * 4.1
        let ay = rh.y + sin(-.pi * 0.72) * 4.1
        ctx.move(to: CGPoint(x: ax - 2.4, y: ay + 0.5))
        ctx.addLine(to: CGPoint(x: ax + 0.3, y: ay - 0.3))
        ctx.addLine(to: CGPoint(x: ax + 0.8, y: ay + 2.4))
        ctx.strokePath()

        // Compact bottom readout badge (scale + optional angle / flip marker + edit hint)
        var statusStr = String(format: "%.0f%%", scale * 100)
        let roundedDeg = Int(rotationDeg.rounded())
        if roundedDeg != 0 { statusStr += " · \(roundedDeg)°" }
        if flipped { statusStr += " · ⇄" }
        statusStr += isEnglish ? " · Edit (2× exit)" : " · 编辑框 (双击退出)"
        let sAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let sns = NSAttributedString(string: statusStr, attributes: sAttrs)
        let ssz = sns.size()
        let pill = CGRect(x: 180 - (ssz.width + 12) * 0.5, y: 298 - (ssz.height + 4) * 0.5, width: ssz.width + 12, height: ssz.height + 4)
        ctx.setFillColor(NSColor(calibratedRed: 0.12, green: 0.13, blue: 0.16, alpha: 0.82).cgColor)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.fillPath()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        sns.draw(at: CGPoint(x: pill.midX - ssz.width * 0.5, y: pill.midY - ssz.height * 0.5))
        NSGraphicsContext.restoreGraphicsState()

        ctx.restoreGState()
    }

    static func headPosition(_ physics: CatPhysics, coat: CatCoatTheme) -> CGPoint {
        headPosition(physics, skin: SkinSpec.builtIn(coat))
    }

    static func headPosition(_ physics: CatPhysics, skin: SkinSpec) -> CGPoint {
        let headLift: CGFloat = build(skin).headLift
        let scruff = max(0, min(1, physics.scruffDrag.value))
        return CGPoint(
            x: CatPhysics.seatAnchor.x + physics.bodyShiftX.value + physics.bodyTilt.value * 36 + physics.headYaw.value * KuroRig.headShiftPerYaw,
            y: 126 + headLift + physics.headOffsetY.value + physics.headPitch.value * 4.8 + physics.breathingOffset * 1.1 - scruff * 22.0
        )
    }

    // MARK: - Mini White Mouse

    private struct MouseCacheKey: Equatable {
        let kbSkin: KeyboardSkinSpec
        let scale: CGSize
    }
    private static var idleMouseCache: [(key: MouseCacheKey, bitmap: KeyboardBitmap)] = []
    private static let maxRasterCacheSlots = 4

    private static func currentRasterScale(in ctx: CGContext) -> CGSize {
        let transform = ctx.userSpaceToDeviceSpaceTransform
        func rasterScale(_ value: CGFloat) -> CGFloat { min(4, max(1, (value * 4).rounded(.up) / 4)) }
        return CGSize(width: rasterScale(hypot(transform.a, transform.b)),
                      height: rasterScale(hypot(transform.c, transform.d)))
    }

    private static func drawMouse(in ctx: CGContext, physics: CatPhysics, kbSkin: KeyboardSkinSpec) {
        let center = CGPoint(
            x: CatPhysics.mouseBaseCenter.x + physics.mouseOffset.point.x,
            y: CatPhysics.mouseBaseCenter.y + physics.mouseOffset.point.y
        )
        let pressShift = max(physics.mousePressLeft.value, max(physics.mousePressRight.value, physics.mousePressMiddle.value)) * 1.6

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y + pressShift)
        ctx.rotate(by: 0.22) // angled naturally for the cat's right paw (facing the cat!)

        let isPressed = physics.mousePressLeft.value > 0.05
            || physics.mousePressRight.value > 0.05
            || physics.mousePressMiddle.value > 0.05
        if !isPressed {
            let scale = currentRasterScale(in: ctx)
            let key = MouseCacheKey(kbSkin: kbSkin, scale: scale)
            var resolved: KeyboardBitmap?
            if let idx = idleMouseCache.firstIndex(where: { $0.key == key }) {
                let hit = idleMouseCache.remove(at: idx)
                idleMouseCache.append(hit)
                resolved = hit.bitmap
            } else if let bmp = KeyboardBitmap(bounds: CGRect(x: -16, y: -19, width: 32, height: 39), scale: scale, draw: { mctx in
                drawMouseVector(in: mctx, pressLeft: 0, pressRight: 0, pressMiddle: 0, kbSkin: kbSkin)
            }) {
                idleMouseCache.append((key, bmp))
                if idleMouseCache.count > maxRasterCacheSlots {
                    idleMouseCache.removeFirst(idleMouseCache.count - maxRasterCacheSlots)
                }
                resolved = bmp
            }
            if let bmp = resolved {
                bmp.draw(in: ctx)
                ctx.restoreGState()
                return
            }
        }

        drawMouseVector(in: ctx, pressLeft: physics.mousePressLeft.value, pressRight: physics.mousePressRight.value,
                        pressMiddle: physics.mousePressMiddle.value, kbSkin: kbSkin)
        ctx.restoreGState()
    }

    private static func drawMouseVector(in ctx: CGContext, pressLeft: CGFloat, pressRight: CGFloat, pressMiddle: CGFloat, kbSkin: KeyboardSkinSpec) {
        // Soft underside shadow
        ctx.saveGState()
        ctx.setFillColor(NSColor(calibratedWhite: 0.0, alpha: 0.24).cgColor)
        ctx.fillEllipse(in: CGRect(x: -13.5, y: -13.5 + 4.0, width: 27, height: 31))
        ctx.restoreGState()

        let bodyRect = CGRect(x: -13.5, y: -16.5, width: 27, height: 33)
        let bodyColor = kbSkin.mouseBody.ns
        let borderColor = kbSkin.mouseBorder.ns
        let wheelColor = kbSkin.wheel.ns

        // Mouse body (palm-rest dome toward cat at top, click buttons & scroll wheel away from cat at bottom!)
        ctx.setFillColor(bodyColor.cgColor)
        ctx.fillEllipse(in: bodyRect)

        // Subtle click flash highlight (cat-facing: left button = inner right side, right button = outer left side!)
        if pressLeft > 0.05 {
            ctx.saveGState()
            ctx.addEllipse(in: bodyRect)
            ctx.clip()
            ctx.setFillColor(NSColor(calibratedRed: 0.79, green: 0.95, blue: 0.25, alpha: 0.38 * pressLeft).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 14, height: 17))
            ctx.restoreGState()
        }
        if pressRight > 0.05 {
            ctx.saveGState()
            ctx.addEllipse(in: bodyRect)
            ctx.clip()
            ctx.setFillColor(NSColor(calibratedRed: 0.79, green: 0.95, blue: 0.25, alpha: 0.38 * pressRight).cgColor)
            ctx.fill(CGRect(x: -14, y: 0, width: 14, height: 17))
            ctx.restoreGState()
        }

        // Button split seam pointing forward (bottom, away from cat!)
        ctx.setStrokeColor(borderColor.withAlphaComponent(0.32).cgColor)
        ctx.setLineWidth(1.05)
        ctx.move(to: CGPoint(x: 0, y: 16))
        ctx.addLine(to: CGPoint(x: 0, y: 1.5))
        ctx.strokePath()

        // Signature amber scroll wheel on the front (bottom) half facing away from cat
        let wheelPress = max(0, min(1, pressMiddle))
        let wheelRect = CGRect(x: -1.9, y: 2.5 + wheelPress, width: 3.8, height: 8.5 - wheelPress)
        let wheelPath = CGPath(roundedRect: wheelRect, cornerWidth: 1.9, cornerHeight: 1.9, transform: nil)
        ctx.setFillColor(blendColor(wheelColor, .white, t: 0.6 * wheelPress).cgColor)
        ctx.addPath(wheelPath)
        ctx.fillPath()

        // Outer crisp outline
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(1.7)
        ctx.strokeEllipse(in: bodyRect)
    }

    // MARK: - Mini Angled 65% Mechanical Keyboard (facing the cat!)

    private struct KeyboardBitmap {
        let image: CGImage
        let bounds: CGRect

        init?(bounds: CGRect, scale: CGSize, draw: (CGContext) -> Void) {
            let pixels = CGRect(x: bounds.minX * scale.width, y: bounds.minY * scale.height,
                                width: bounds.width * scale.width, height: bounds.height * scale.height).integral
            guard let ctx = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: rgbColorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.translateBy(x: -pixels.minX, y: pixels.maxY)
            ctx.scaleBy(x: scale.width, y: -scale.height)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            draw(ctx)
            guard let image = ctx.makeImage() else { return nil }
            self.image = image
            self.bounds = CGRect(x: pixels.minX / scale.width, y: pixels.minY / scale.height,
                                 width: pixels.width / scale.width, height: pixels.height / scale.height)
        }

        func draw(in ctx: CGContext) {
            ctx.saveGState()
            ctx.translateBy(x: bounds.minX, y: bounds.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(origin: .zero, size: bounds.size))
            ctx.restoreGState()
        }
    }

    private struct KeyboardStyle: Equatable {
        let kbSkin: KeyboardSkinSpec
        let showLegends: Bool
        let flipped: Bool
        let levelKeyboard: Bool
        let scale: CGSize
    }

    private struct RGBAColor: Equatable {
        let r, g, b, a: CGFloat
        init(_ ns: NSColor) {
            let c = ns.usingColorSpace(.deviceRGB) ?? ns
            r = c.redComponent; g = c.greenComponent; b = c.blueComponent; a = c.alphaComponent
        }
        init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
            self.r = r; self.g = g; self.b = b; self.a = a
        }
        func blended(with other: RGBAColor, t: CGFloat) -> RGBAColor {
            let k = max(0, min(1, t))
            return RGBAColor(
                r: r + (other.r - r) * k,
                g: g + (other.g - g) * k,
                b: b + (other.b - b) * k,
                a: a + (other.a - a) * k
            )
        }
        var cg: CGColor {
            CGColor(colorSpace: rgbColorSpace, components: [r, g, b, a]) ?? NSColor(calibratedRed: r, green: g, blue: b, alpha: a).cgColor
        }
    }

    private struct KeyboardArtwork {
        let style: KeyboardStyle
        let bounds: CGRect
        let chassis: KeyboardBitmap?
        let idle: KeyboardBitmap?
        let legends: KeyboardBitmap?
        let keys: [KeyboardKeyArtwork]
        let keyByKey: [PhysicalKey: KeyboardKeyArtwork]
        let deckPath: CGPath
        let deckStart: CGPoint
        let deckEnd: CGPoint
    }

    private struct KeyboardKeyArtwork {
        let key: PhysicalKey
        let center: CGPoint
        let path: CGPath
        let erasePath: CGPath
        let fill: NSColor
        let fillRGBA: RGBAColor
        let border: CGColor
        let projectionT: CGFloat
        let legend: KeyboardBitmap?
        let resting: KeyboardBitmap?
    }

    private struct MarqueeCycleKey: Equatable {
        let style: KeyboardStyle
        let glowColor: RGBAColor
        let steps: Int
        let mode: KeyboardMarqueeMode
    }

    // Multi-slot LRU caches prevent desktop overlay + settings preview + studio preview from thrashing each other's
    // rasterized 61-key CoreText bitmaps when rendered at different scales in the same process.
    private static var keyboardArtworkCache: [KeyboardArtwork] = []
    private static var marqueeCycleCaches: [(key: MarqueeCycleKey, bitmaps: [Int: KeyboardBitmap])] = []
    private static let marqueeStops: [CGFloat] = (0..<24).map { CGFloat($0) / 23.0 }
    static private(set) var keyboardArtworkRebuildCount: Int = 0

    static func resetRenderCacheStatsForTests() {
        keyboardArtworkRebuildCount = 0
        keyboardArtworkCache.removeAll(keepingCapacity: false)
        marqueeCycleCaches.removeAll(keepingCapacity: false)
    }

    private static func drawKeyboard(
        in ctx: CGContext,
        physics: CatPhysics,
        kbSkin: KeyboardSkinSpec,
        eyeTheme: EyeColorTheme,
        showLegends: Bool,
        flipped: Bool,
        marquee: Bool
    ) {
        let scale = currentRasterScale(in: ctx)
        let style = KeyboardStyle(kbSkin: kbSkin, showLegends: showLegends, flipped: flipped,
                                  levelKeyboard: KeyboardLayout.levelKeyboard, scale: scale)
        let artwork: KeyboardArtwork
        if let idx = keyboardArtworkCache.firstIndex(where: { $0.style == style }) {
            let hit = keyboardArtworkCache.remove(at: idx)
            keyboardArtworkCache.append(hit)
            artwork = hit
        } else {
            let built = makeKeyboardArtwork(style: style)
            keyboardArtworkRebuildCount += 1
            keyboardArtworkCache.append(built)
            if keyboardArtworkCache.count > maxRasterCacheSlots {
                keyboardArtworkCache.removeFirst(keyboardArtworkCache.count - maxRasterCacheSlots)
            }
            artwork = built
        }

        let glowBaseColor = eyeTheme.glowColor
        if !marquee, physics.keyGlow.isEmpty, let idle = artwork.idle {
            idle.draw(in: ctx)
            return
        }

        let glowRGBA = RGBAColor(glowBaseColor)
        let marqueeMode = physics.effectiveMarqueeMode
        if marquee && physics.keyGlow.isEmpty {
            let asleep = physics.sleepiness >= 0.95
            let steps = marqueeSteps(asleep: asleep)
            let bucket = marqueeBucket(phase: physics.marqueePhase, asleep: asleep)
            let cKey = MarqueeCycleKey(style: style, glowColor: glowRGBA, steps: steps, mode: marqueeMode)
            let cacheIdx: Int
            if let existing = marqueeCycleCaches.firstIndex(where: { $0.key == cKey }) {
                let entry = marqueeCycleCaches.remove(at: existing)
                marqueeCycleCaches.append(entry)
                cacheIdx = marqueeCycleCaches.count - 1
            } else {
                marqueeCycleCaches.append((cKey, Dictionary(minimumCapacity: steps)))
                if marqueeCycleCaches.count > 2 {
                    marqueeCycleCaches.removeFirst(marqueeCycleCaches.count - 2)
                }
                cacheIdx = marqueeCycleCaches.count - 1
            }
            if let cached = marqueeCycleCaches[cacheIdx].bitmaps[bucket] {
                cached.draw(in: ctx)
                return
            }
            let qPhase = CGFloat(bucket) / CGFloat(steps)
            if let bmp = KeyboardBitmap(bounds: artwork.bounds, scale: style.scale, draw: { mctx in
                renderMarqueeKeyboard(in: mctx, artwork: artwork, phase: qPhase,
                                      glowBaseColor: glowBaseColor, mode: marqueeMode)
            }) {
                marqueeCycleCaches[cacheIdx].bitmaps[bucket] = bmp
                bmp.draw(in: ctx)
                return
            }
        }

        if !marquee, !physics.keyGlow.isEmpty, let idle = artwork.idle {
            idle.draw(in: ctx)
            for (k, glow) in physics.keyGlow where glow > 0.01 {
                guard let keyArt = artwork.keyByKey[k] else { continue }
                ctx.saveGState()
                ctx.addPath(keyArt.erasePath)
                ctx.clip()
                artwork.chassis?.draw(in: ctx)
                ctx.restoreGState()
                drawKeyboardKey(keyArt, in: ctx, glow: glow, glowRGBA: glowRGBA, backlight: nil, drawLegend: true)
            }
        } else {
            artwork.chassis?.draw(in: ctx)
            let phase = physics.marqueePhase.truncatingRemainder(dividingBy: 1)
            let backlight = marquee
                ? KeyboardMarquee(phase: phase, color: hsvColor(hue: phase + 0.52, saturation: 0.55, value: 1),
                                  start: artwork.deckStart, end: artwork.deckEnd, mode: marqueeMode)
                : nil
            if let backlight { drawMarquee(backlight, in: ctx, clippedTo: artwork.deckPath) }
            let batchLegends = physics.keyGlow.isEmpty && artwork.legends != nil
            for key in artwork.keys {
                drawKeyboardKey(key, in: ctx, glow: physics.keyGlow[key.key] ?? 0,
                                glowRGBA: glowRGBA, backlight: backlight, drawLegend: !batchLegends)
            }
            if batchLegends {
                artwork.legends?.draw(in: ctx)
            }
        }

        // Signature soft chartreuse backlit glow halos on active keys (gated by keyboardKeyGlow)!
        if CatSettings.shared.keyboardKeyGlow {
            for (key, glow) in physics.keyGlow where glow > 0.05 {
                let center = KeyboardLayout.canvasPoint(for: key)
                drawRadialGlow(in: ctx, center: center, radius: 17.0 + glow * 6.0,
                               color: glowBaseColor.withAlphaComponent(0.36 * glow))
            }
        }
    }

    private static func renderMarqueeKeyboard(
        in ctx: CGContext,
        artwork: KeyboardArtwork,
        phase: CGFloat,
        glowBaseColor: NSColor,
        mode: KeyboardMarqueeMode
    ) {
        artwork.chassis?.draw(in: ctx)
        let backlight = KeyboardMarquee(phase: phase, color: hsvColor(hue: phase + 0.52, saturation: 0.55, value: 1),
                                        start: artwork.deckStart, end: artwork.deckEnd, mode: mode)
        drawMarquee(backlight, in: ctx, clippedTo: artwork.deckPath)
        let glowRGBA = RGBAColor(glowBaseColor)
        let batchLegends = artwork.legends != nil
        for key in artwork.keys {
            drawKeyboardKey(key, in: ctx, glow: 0, glowRGBA: glowRGBA, backlight: backlight, drawLegend: !batchLegends)
        }
        if batchLegends {
            artwork.legends?.draw(in: ctx)
        }
    }

    private static func makeKeyboardArtwork(style: KeyboardStyle) -> KeyboardArtwork {
        let tl = KeyboardLayout.screenQuadPoint(su: -0.012, sv: -0.04)
        let tr = KeyboardLayout.screenQuadPoint(su: 1.012, sv: -0.04)
        let bl = KeyboardLayout.screenQuadPoint(su: -0.016, sv: 1.04)
        let br = KeyboardLayout.screenQuadPoint(su: 1.016, sv: 1.04)

        let caseDepth: CGFloat = 4.5

        let shadowPath = roundedQuadPath(
            tl: CGPoint(x: tl.x, y: tl.y + caseDepth + 2),
            tr: CGPoint(x: tr.x, y: tr.y + caseDepth + 2),
            br: CGPoint(x: br.x, y: br.y + caseDepth + 3),
            bl: CGPoint(x: bl.x, y: bl.y + caseDepth + 3),
            radius: 6
        )

        // Dark 3D chassis lower lip (built-in or imported .kurokb / keyboard.json skin!)
        let kb = style.kbSkin
        let baseColor = kb.base.ns
        let deckColor = kb.deck.ns
        let keyColor = kb.key.ns
        let keyBorderColor = kb.keyBorder.ns
        let accentColor = kb.accent.ns

        let lowerChassis = roundedQuadPath(
            tl: CGPoint(x: tl.x, y: tl.y + caseDepth),
            tr: CGPoint(x: tr.x, y: tr.y + caseDepth),
            br: CGPoint(x: br.x, y: br.y + caseDepth),
            bl: CGPoint(x: bl.x, y: bl.y + caseDepth),
            radius: 5.5
        )
        let topChassis = roundedQuadPath(tl: tl, tr: tr, br: br, bl: bl, radius: 5.0)
        let bounds = shadowPath.boundingBoxOfPath.union(lowerChassis.boundingBoxOfPath)
            .union(topChassis.boundingBoxOfPath).insetBy(dx: -2, dy: -2)
        let chassis = KeyboardBitmap(bounds: bounds, scale: style.scale) { ctx in
            ctx.setFillColor(NSColor(calibratedWhite: 0, alpha: 0.22).cgColor)
            ctx.addPath(shadowPath)
            ctx.fillPath()
            ctx.setFillColor(baseColor.cgColor)
            ctx.addPath(lowerChassis)
            ctx.fillPath()
            ctx.setFillColor(deckColor.cgColor)
            ctx.addPath(topChassis)
            ctx.fillPath()
        }

        let deckDX = br.x - tl.x
        let deckDY = br.y - tl.y
        let deckLenSq = max(0.001, deckDX * deckDX + deckDY * deckDY)

        // Individual keycaps — tight clean mechanical spacing matching the reference video
        let padU: CGFloat = 0.0028
        let padV: CGFloat = 0.014
        let border = keyBorderColor.cgColor

        let keys = KeyboardLayout.keycaps.map { cap -> KeyboardKeyArtwork in
            // 180° rotated to face the cat: su = 1 - u, sv = 1 - v
            let su0 = (1.0 - (cap.xUnits + cap.widthUnits)) + padU
            let su1 = (1.0 - cap.xUnits) - padU
            let sv0 = (1.0 - CGFloat(cap.row + 1) / 5.0) + padV
            let sv1 = (1.0 - CGFloat(cap.row) / 5.0) - padV

            let kTL = KeyboardLayout.screenQuadPoint(su: su0, sv: sv0)
            let kTR = KeyboardLayout.screenQuadPoint(su: su1, sv: sv0)
            let kBR = KeyboardLayout.screenQuadPoint(su: su1, sv: sv1)
            let kBL = KeyboardLayout.screenQuadPoint(su: su0, sv: sv1)

            let kPath = roundedQuadPath(tl: kTL, tr: kTR, br: kBR, bl: kBL, radius: 1.6)
            let erasePath = roundedQuadPath(
                tl: KeyboardLayout.screenQuadPoint(su: su0 - padU * 0.55, sv: sv0 - padV * 0.45),
                tr: KeyboardLayout.screenQuadPoint(su: su1 + padU * 0.55, sv: sv0 - padV * 0.45),
                br: KeyboardLayout.screenQuadPoint(su: su1 + padU * 0.55, sv: sv1 + padV * 0.45),
                bl: KeyboardLayout.screenQuadPoint(su: su0 - padU * 0.55, sv: sv1 + padV * 0.45),
                radius: 1.8
            )
            let center = CGPoint(x: (kTL.x + kTR.x + kBR.x + kBL.x) * 0.25,
                                 y: (kTL.y + kTR.y + kBR.y + kBL.y) * 0.25)
            let fill = cap.isAmberAccent ? accentColor : keyColor
            let keyBounds = kPath.boundingBoxOfPath.insetBy(dx: -2, dy: -2)
            var legendBitmap: KeyboardBitmap?
            if style.showLegends {
                let isSpace = cap.key == .space
                let legend = isSpace ? "space" : keycapLegend(cap.key)
                if !legend.isEmpty {
                    var labelCenter = center
                    if isSpace {
                        // The spacebar sits right under the cat: its legs hide the middle, and an
                        // unlabeled visible end looked like an odd blank patch beside the cat.
                        // Label the end that stays visible instead.
                        labelCenter = KeyboardLayout.screenQuadPoint(su: su0 + (su1 - su0) * 0.82, sv: (sv0 + sv1) * 0.5)
                    }
                    let textColor: NSColor
                    if cap.isAmberAccent {
                        textColor = kb.accent.luminance >= 0.45
                            ? NSColor(calibratedRed: 0.14, green: 0.14, blue: 0.16, alpha: 0.82)
                            : NSColor(calibratedRed: 0.96, green: 0.96, blue: 0.98, alpha: 0.90)
                    } else if kb.darkText {
                        textColor = NSColor(calibratedRed: 0.14, green: 0.14, blue: 0.16, alpha: 0.78)
                    } else {
                        textColor = NSColor(calibratedRed: 0.88, green: 0.90, blue: 0.92, alpha: 0.82)
                    }
                    let fontSize: CGFloat = legend.count <= 1 ? 5.2 : 4.2
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                        .foregroundColor: textColor
                    ]
                    let str = NSAttributedString(string: legend, attributes: attrs)
                    let size = str.size()
                    let textRect = CGRect(x: -size.width * 0.5, y: -size.height * 0.5,
                                          width: size.width, height: size.height)
                    // Keyboard faces the cat (180°), so legends read upright from the cat's seat.
                    let legendAngle: CGFloat = style.levelKeyboard ? .pi : (.pi + 0.052)
                    var transform = CGAffineTransform(translationX: labelCenter.x, y: labelCenter.y).rotated(by: legendAngle)
                    if style.flipped { transform = transform.scaledBy(x: -1, y: 1) }
                    legendBitmap = KeyboardBitmap(bounds: textRect.applying(transform).insetBy(dx: -2, dy: -2),
                                                  scale: style.scale) { ctx in
                        ctx.concatenate(transform)
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                        str.draw(at: textRect.origin)
                        NSGraphicsContext.restoreGraphicsState()
                    }
                }
            }
            let restingBounds = legendBitmap.map { keyBounds.union($0.bounds) } ?? keyBounds
            let resting = KeyboardBitmap(bounds: restingBounds, scale: style.scale) { ctx in
                drawKeycap(in: ctx, path: kPath, fill: fill.cgColor, border: border)
                legendBitmap?.draw(in: ctx)
            }
            let projT = max(0, min(1, ((center.x - tl.x) * deckDX + (center.y - tl.y) * deckDY) / deckLenSq))
            return KeyboardKeyArtwork(key: cap.key, center: center, path: kPath, erasePath: erasePath,
                                      fill: fill, fillRGBA: RGBAColor(fill), border: border,
                                      projectionT: projT, legend: legendBitmap, resting: resting)
        }

        let legends: KeyboardBitmap? = style.showLegends
            ? KeyboardBitmap(bounds: bounds, scale: style.scale) { ctx in
                for key in keys { key.legend?.draw(in: ctx) }
            }
            : nil

        let glowRGBA = RGBAColor(accentColor)
        let idle = KeyboardBitmap(bounds: bounds, scale: style.scale) { ctx in
            chassis?.draw(in: ctx)
            for key in keys {
                drawKeyboardKey(key, in: ctx, glow: 0, glowRGBA: glowRGBA, backlight: nil, drawLegend: true)
            }
        }
        var keyByKey: [PhysicalKey: KeyboardKeyArtwork] = [:]
        keyByKey.reserveCapacity(keys.count)
        for k in keys { keyByKey[k.key] = k }
        return KeyboardArtwork(style: style, bounds: bounds, chassis: chassis, idle: idle, legends: legends,
                               keys: keys, keyByKey: keyByKey, deckPath: topChassis, deckStart: tl, deckEnd: br)
    }

    private static func drawKeyboardKey(_ key: KeyboardKeyArtwork, in ctx: CGContext, glow: CGFloat,
                                        glowRGBA: RGBAColor, backlight: KeyboardMarquee? = nil,
                                        drawLegend: Bool = true) {
        if backlight == nil, glow == 0, let resting = key.resting {
            resting.draw(in: ctx)
            return
        }

        let pressDepth = glow * 1.9
        let illumination = backlight?.wave(at: key.projectionT) ?? 0
        var rgba = key.fillRGBA
        if let backlight, illumination > 0.015 {
            let lit = backlight.rgba.blended(with: RGBAColor(r: 1, g: 1, b: 1, a: 1), t: illumination * illumination * 0.5)
            rgba = rgba.blended(with: lit, t: illumination * 0.88)
        }
        if glow > 0.02 {
            rgba = rgba.blended(with: glowRGBA, t: glow * 0.55)
        }

        ctx.saveGState()
        if pressDepth != 0 {
            ctx.translateBy(x: 0, y: pressDepth)
        }
        ctx.setFillColor(red: rgba.r, green: rgba.g, blue: rgba.b, alpha: rgba.a)
        if let backlight, illumination > 0.10 {
            let bAlpha = illumination * 215.0 / 255.0
            ctx.setStrokeColor(red: backlight.rgba.r, green: backlight.rgba.g, blue: backlight.rgba.b, alpha: bAlpha)
            ctx.setLineWidth(1.0)
        } else {
            ctx.setStrokeColor(key.border)
            ctx.setLineWidth(0.65)
        }
        ctx.addPath(key.path)
        ctx.drawPath(using: .fillStroke)

        if let backlight, illumination > 0.45 {
            ctx.saveGState()
            ctx.translateBy(x: key.center.x, y: key.center.y)
            ctx.scaleBy(x: 15.0, y: 10.5)
            let bloom = (illumination - 0.45) / 0.55
            drawRadialGlow(in: ctx, center: .zero, radius: 1.0,
                           color: backlight.color.withAlphaComponent(bloom * 135.0 / 255.0))
            ctx.restoreGState()
        }
        if drawLegend {
            key.legend?.draw(in: ctx)
        }
        ctx.restoreGState()
    }

    private static func drawKeycap(in ctx: CGContext, path: CGPath, fill: CGColor, border: CGColor,
                                   borderWidth: CGFloat = 0.65) {
        ctx.setFillColor(fill)
        ctx.setStrokeColor(border)
        ctx.setLineWidth(borderWidth)
        ctx.addPath(path)
        ctx.drawPath(using: .fillStroke)
    }

    private struct KeyboardMarquee {
        let phase: CGFloat
        let color: NSColor
        let rgba: RGBAColor
        let start: CGPoint
        let end: CGPoint
        let mode: KeyboardMarqueeMode
        let dx: CGFloat
        let dy: CGFloat
        let lengthSquared: CGFloat

        init(phase: CGFloat, color: NSColor, start: CGPoint, end: CGPoint,
             mode: KeyboardMarqueeMode = .sweep) {
            self.phase = phase
            self.color = color
            self.rgba = RGBAColor(color)
            self.start = start
            self.end = end
            self.mode = mode
            dx = end.x - start.x
            dy = end.y - start.y
            lengthSquared = dx * dx + dy * dy
        }

        func illumination(at center: CGPoint) -> CGFloat {
            let t = ((center.x - start.x) * dx + (center.y - start.y) * dy) / lengthSquared
            return wave(at: max(0, min(1, t)))
        }

        func wave(at t: CGFloat) -> CGFloat {
            switch mode {
            case .sweep, .all:
                let distance = phase - t
                return exp(-(distance < 0 ? distance + 1 : distance) / 0.125)
            case .loop:
                // Circular distance so the trail leaving the right edge re-enters on the left.
                var distance = (phase - t).truncatingRemainder(dividingBy: 1)
                if distance < 0 { distance += 1 }
                return exp(-distance / 0.125)
            case .ripple:
                // Ring expanding from the deck centre (t = 0.5) towards both edges (t = 0 / 1).
                let fromCenter = abs(t - 0.5) * 2
                return exp(-abs(phase - fromCenter) / 0.10)
            }
        }

        /// Screen positions of the bright light heads for this mode.
        func headPoints() -> [CGPoint] {
            func point(at t: CGFloat) -> CGPoint {
                CGPoint(x: start.x + dx * t, y: start.y + dy * t)
            }
            switch mode {
            case .sweep, .all:
                return [point(at: phase)]
            case .loop:
                // While wrapping, fade in the head entering from the left edge as well.
                return phase > 0.85 ? [point(at: phase), point(at: phase - 1)] : [point(at: phase)]
            case .ripple:
                // Two symmetric heads travelling from the centre towards each edge.
                let half = phase * 0.5
                return [point(at: 0.5 - half), point(at: 0.5 + half)]
            }
        }
    }

    private static var marqueeGradientCache: [Int: CGGradient] = [:]

    private static func drawMarquee(_ light: KeyboardMarquee, in ctx: CGContext, clippedTo deck: CGPath) {
        ctx.saveGState()
        ctx.addPath(deck)
        ctx.clip()
        let bucket = ((Int((light.phase * 60.0).rounded()) % 60) + 60) % 60
        // Mode-dependent wave shapes must not share gradient cache entries.
        let cacheKey = bucket * 4 + light.mode.rawValue
        let band: CGGradient?
        if let cached = marqueeGradientCache[cacheKey] {
            band = cached
        } else {
            let colors = marqueeStops.map { stop in
                light.color.withAlphaComponent(light.wave(at: stop) * 200.0 / 255.0).cgColor
            }
            band = CGGradient(colorsSpace: rgbColorSpace, colors: colors as CFArray, locations: marqueeStops)
            if let band { marqueeGradientCache[cacheKey] = band }
        }
        if let band {
            ctx.drawLinearGradient(band, start: light.start, end: light.end,
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        for head in light.headPoints() {
            drawRadialGlow(in: ctx, center: head, radius: 44.0,
                           color: NSColor(calibratedRed: 240.0 / 255, green: 252.0 / 255, blue: 1, alpha: 150.0 / 255))
        }
        ctx.restoreGState()
    }

    // MARK: - Skin part mapping & geometry caches

    private struct HeadTransform {
        let cy: CGFloat, sy: CGFloat, cp: CGFloat, sp: CGFloat
        let cTilt: CGFloat, sTilt: CGFloat
        let headScale: CGFloat
        let isDome: Bool

        init(yaw: CGFloat, pitch: CGFloat, tilt: CGFloat, headScale: CGFloat, isDome: Bool) {
            let yawRad = yaw * KuroRig.yawPerUnit
            let pitchRad = pitch * KuroRig.pitchPerUnit
            self.cy = cos(yawRad)
            self.sy = sin(yawRad)
            self.cp = cos(pitchRad)
            self.sp = sin(pitchRad)
            self.cTilt = cos(tilt)
            self.sTilt = sin(tilt)
            self.headScale = headScale
            self.isDome = isDome
        }

        func mapRelative(_ p: CGPoint, skull: Bool, whiteSurface: Bool = false) -> CGPoint {
            let projected: CGPoint
            if skull {
                projected = p
            } else {
                let depth: CGFloat
                if isDome {
                    let rx = p.x / KuroRig.domeRadiusX
                    let ry = p.y / KuroRig.domeRadiusY
                    let radius = max(0.0, 1.0 - rx * rx - ry * ry)
                    let surface = whiteSurface ? radius * radius * (3.0 - 2.0 * radius) : sqrt(radius)
                    depth = KuroRig.domeDepth * surface
                } else {
                    depth = KuroRig.planeDepth
                }
                let x1 = p.x * cy + depth * sy
                let z1 = -p.x * sy + depth * cy
                let y2 = p.y * cp + z1 * sp
                projected = CGPoint(x: x1, y: y2)
            }
            let px = projected.x * headScale
            let py = projected.y * headScale
            return CGPoint(x: px * cTilt - py * sTilt,
                           y: px * sTilt + py * cTilt)
        }
    }

    private struct BodyTransform {
        let sxTotal: CGFloat, sy: CGFloat
        let c: CGFloat, s: CGFloat

        init(bodyWidth: CGFloat, bodySquash: CGFloat, lieIntensity: CGFloat, bodyTilt: CGFloat) {
            let lie = max(0.0, min(1.0, lieIntensity))
            let lieS = lie * lie * (3.0 - 2.0 * lie)
            self.sy = bodySquash * (1.0 - lieS * KuroRig.lieSquash)
            let sx = (1.0 + (1.0 - bodySquash) * KuroRig.squashWiden) * (1.0 + lieS * KuroRig.lieWiden)
            self.sxTotal = bodyWidth * sx
            self.c = cos(bodyTilt)
            self.s = sin(bodyTilt)
        }

        func mapRelative(_ p: CGPoint) -> CGPoint {
            let rx = p.x * sxTotal
            let ry = p.y * sy
            return CGPoint(x: rx * c - ry * s,
                           y: rx * s + ry * c)
        }
    }

    private struct PartGradientKey: Hashable {
        let grad: SkinPartGradient
        let srgb: Bool
    }

    private struct ColorPairKey: Hashable {
        let first: SkinColor
        let second: SkinColor
        let srgb: Bool
    }

    private struct PointsGradients {
        let mask: CGGradient?
        let muzzle: CGGradient?
    }

    private struct HeadGeometryKey: Hashable {
        let skinId: String
        let srgb: Bool
        let headScale: CGFloat
        let cheekFullness: CGFloat
        let isDome: Bool
        let regionCount: Int
        let markCount: Int
        let yaw: CGFloat
        let pitch: CGFloat
        let tilt: CGFloat
        let coverage: CGFloat
    }

    private struct HeadGeometryEntry {
        let jawBodyPath: CGPath?
        let jawHeadPath: CGPath?
        let bibPathNormal: CGPath?
        let bibPathWhite: CGPath?
        let headRegions: [(path: CGPath, color: CGColor)]
        let markPaths: [CGPath?]
        let markColors: [CGColor?]
    }

    private struct BodyGeometryKey: Hashable {
        let skinId: String
        let srgb: Bool
        let bodyWidth: CGFloat
        let regionCount: Int
        let markCount: Int
        let bodySquash: CGFloat
        let lieIntensity: CGFloat
        let bodyTilt: CGFloat
    }

    private struct BodyGeometryEntry {
        let bodyRegions: [(path: CGPath, color: CGColor)]
        let markPaths: [CGPath?]
        let markColors: [CGColor?]
    }

    private static var jawSideCache: [CGFloat: (body: [CGPoint], head: [CGPoint])] = [:]
    private static var partGradientCache: [PartGradientKey: CGGradient] = [:]
    private static var bodyShadeGradientCache: [ColorPairKey: CGGradient] = [:]
    private static var pointsGradientCache: [ColorPairKey: PointsGradients] = [:]
    private static var headGeometryCache: [HeadGeometryKey: HeadGeometryEntry] = [:]
    private static var bodyGeometryCache: [BodyGeometryKey: BodyGeometryEntry] = [:]

    private struct HeadBakedKey: Hashable {
        let geoKey: HeadGeometryKey
        let rasterScale: CGFloat
        let coverageActive: Bool
    }
    private struct BakedTexture {
        let image: CGImage
        let bounds: CGRect
    }
    private static var headMarksBakedCache: [HeadBakedKey: BakedTexture] = [:]

    static func purgeVolatileCaches() {
        marqueeCycleCaches.removeAll(keepingCapacity: false)
        marqueeGradientCache.removeAll(keepingCapacity: false)
        headMarksBakedCache.removeAll(keepingCapacity: false)
        if keyboardArtworkCache.count > 1 {
            keyboardArtworkCache.removeFirst(keyboardArtworkCache.count - 1)
        }
        if idleMouseCache.count > 1 {
            idleMouseCache.removeFirst(idleMouseCache.count - 1)
        }
    }

    private static func cachedHeadBakedMarks(
        skin: SkinSpec,
        headGeo: HeadGeometryEntry,
        headTx: HeadTransform,
        geoKey: HeadGeometryKey,
        rasterScale: CGFloat,
        coverageActive: Bool,
        srgb: Bool
    ) -> BakedTexture? {
        let qScale = max(1.0, min(3.0, (rasterScale * 2.0).rounded() / 2.0))
        let key = HeadBakedKey(geoKey: geoKey, rasterScale: qScale, coverageActive: coverageActive)
        if let hit = headMarksBakedCache[key] { return hit }
        if headMarksBakedCache.count >= 8 {
            headMarksBakedCache.removeAll(keepingCapacity: true)
        }
        let bounds = CGRect(x: -100, y: -100, width: 200, height: 200)
        let pxW = max(1, Int((bounds.width * qScale).rounded()))
        let pxH = max(1, Int((bounds.height * qScale).rounded()))
        let cs = srgb ? srgbColorSpace : rgbColorSpace
        guard let bctx = CGContext(
            data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: pxW * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        bctx.setAllowsAntialiasing(true)
        bctx.setShouldAntialias(true)
        bctx.translateBy(x: 0, y: CGFloat(pxH))
        bctx.scaleBy(x: qScale, y: -qScale)
        bctx.translateBy(x: -bounds.minX, y: -bounds.minY)

        for region in skin.regions where region.space == .head || region.space == .skull {
            drawRegion(in: bctx, region, srgb: srgb) { p in
                headTx.mapRelative(p, skull: region.space == .skull)
            }
        }
        for (idx, mark) in skin.marks.enumerated() where mark.space == .head || mark.space == .skull {
            if mark.clipToBib && !coverageActive { continue }
            let needsBrushRender = mark.stroke && (mark.brush != .round || mark.points.count <= 1)
            if needsBrushRender {
                drawMark(in: bctx, mark, srgb: srgb) { p in
                    headTx.mapRelative(p, skull: mark.space == .skull)
                }
            } else if let mPath = headGeo.markPaths[idx], let mColor = headGeo.markColors[idx] {
                if !mark.stroke {
                    bctx.setFillColor(mColor)
                    bctx.addPath(mPath)
                    bctx.fillPath()
                } else {
                    bctx.setStrokeColor(mColor)
                    bctx.setLineWidth(mark.width)
                    bctx.setLineCap(.round)
                    bctx.setLineJoin(.round)
                    bctx.addPath(mPath)
                    bctx.strokePath()
                }
            }
        }
        guard let img = bctx.makeImage() else { return nil }
        let entry = BakedTexture(image: img, bounds: bounds)
        headMarksBakedCache[key] = entry
        return entry
    }

    private static func cachedJawSide(head: Bool, cheekFullness: CGFloat) -> [CGPoint] {
        if let hit = jawSideCache[cheekFullness] {
            return head ? hit.head : hit.body
        }
        if jawSideCache.count > 16 {
            jawSideCache.removeAll(keepingCapacity: true)
        }
        let entry = (
            body: SkinSpec.jawSide(head: false, cheekFullness: cheekFullness),
            head: SkinSpec.jawSide(head: true, cheekFullness: cheekFullness)
        )
        jawSideCache[cheekFullness] = entry
        return head ? entry.head : entry.body
    }

    private static func cachedPartGradient(_ g: SkinPartGradient, srgb: Bool = false) -> CGGradient? {
        let key = PartGradientKey(grad: g, srgb: srgb)
        if let hit = partGradientCache[key] { return hit }
        if partGradientCache.count > 128 { partGradientCache.removeAll(keepingCapacity: true) }
        let stop = max(0.1, min(0.9, g.stop))
        let cols = [(srgb ? g.from.srgbNS : g.from.ns).cgColor,
                    (srgb ? g.to.srgbNS : g.to.ns).cgColor,
                    (srgb ? g.to.srgbNS : g.to.ns).cgColor] as CFArray
        let cs = srgb ? srgbColorSpace : rgbColorSpace
        guard let grad = CGGradient(colorsSpace: cs, colors: cols, locations: [0.0, stop, 1.0]) else { return nil }
        partGradientCache[key] = grad
        return grad
    }

    private static func cachedBodyShadeGradient(body: SkinColor, shade: SkinColor, srgb: Bool = false) -> CGGradient? {
        let key = ColorPairKey(first: body, second: shade, srgb: srgb)
        if let hit = bodyShadeGradientCache[key] { return hit }
        if bodyShadeGradientCache.count > 64 { bodyShadeGradientCache.removeAll(keepingCapacity: true) }
        let colors = [(srgb ? body.srgbNS : body.ns).cgColor, (srgb ? shade.srgbNS : shade.ns).cgColor] as CFArray
        let cs = srgb ? srgbColorSpace : rgbColorSpace
        guard let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.15, 1.0]) else { return nil }
        bodyShadeGradientCache[key] = grad
        return grad
    }

    private static func cachedPointsGradients(point: SkinColor, mid: SkinColor, srgb: Bool = false) -> PointsGradients {
        let key = ColorPairKey(first: point, second: mid, srgb: srgb)
        if let hit = pointsGradientCache[key] { return hit }
        if pointsGradientCache.count > 64 { pointsGradientCache.removeAll(keepingCapacity: true) }
        let pointCG = (srgb ? point.srgbNS : point.ns).cgColor
        let maskCols = [
            pointCG,
            point.withAlpha(0.92, srgb: srgb).cgColor,
            mid.withAlpha(0.62, srgb: srgb).cgColor,
            mid.withAlpha(0.0, srgb: srgb).cgColor
        ] as CFArray
        let muzzleCols = [
            pointCG,
            point.withAlpha(0.85, srgb: srgb).cgColor,
            point.withAlpha(0.0, srgb: srgb).cgColor
        ] as CFArray
        let cs = srgb ? srgbColorSpace : rgbColorSpace
        let entry = PointsGradients(
            mask: CGGradient(colorsSpace: cs, colors: maskCols, locations: [0.0, 0.42, 0.74, 1.0]),
            muzzle: CGGradient(colorsSpace: cs, colors: muzzleCols, locations: [0.0, 0.50, 1.0])
        )
        pointsGradientCache[key] = entry
        return entry
    }

    private static func buildHeadGeometry(skin: SkinSpec, yaw: CGFloat, pitch: CGFloat, tilt: CGFloat, coverage: CGFloat) -> HeadGeometryEntry {
        let isDome = skin.headSurface == .dome
        let t = HeadTransform(yaw: yaw, pitch: pitch, tilt: tilt, headScale: skin.shape.headScale, isDome: isDome)
        let needsJawBody = skin.partGradients["body"] != nil
            || skin.regions.contains { $0.space == .body }
            || skin.marks.contains { $0.space == .body }
        let needsJawHead = (skin.palette.headBody != nil && skin.palette.headBody != skin.palette.body)
            || skin.partGradients["head"] != nil
            || skin.regions.contains { $0.space == .head || $0.space == .skull }
            || skin.marks.contains { $0.space == .head || $0.space == .skull }

        let jawBodyPath: CGPath? = needsJawBody
            ? polyline(cachedJawSide(head: false, cheekFullness: skin.shape.cheekFullness), closed: true) { t.mapRelative($0, skull: false) }
            : nil
        let jawHeadPath: CGPath? = needsJawHead
            ? polyline(cachedJawSide(head: true, cheekFullness: skin.shape.cheekFullness), closed: true) { t.mapRelative($0, skull: false) }
            : nil

        var headRegions: [(path: CGPath, color: CGColor)] = []
        for region in skin.regions where region.space == .head || region.space == .skull {
            let isSkull = region.space == .skull
            let p = polyline(region.flat, closed: true) { t.mapRelative($0, skull: isSkull) }
            headRegions.append((p, sc(region.fill, skin).cgColor))
        }

        let bib = coverage > 0
            ? skin.marks.first { $0.space == .head && !$0.stroke && isMilkMark($0) && $0.points.contains { abs($0.x) > 46 } }
            : nil
        var bibPathNormal: CGPath?
        var bibPathWhite: CGPath?

        var markPaths = [CGPath?](repeating: nil, count: skin.marks.count)
        var markColors = [CGColor?](repeating: nil, count: skin.marks.count)

        for (idx, mark) in skin.marks.enumerated() {
            if mark.clipToBib && coverage == 0 { continue }
            switch mark.space {
            case .skull:
                markPaths[idx] = polyline(mark.points, closed: !mark.stroke) { t.mapRelative($0, skull: true) }
                markColors[idx] = sc(mark.color, skin).cgColor
            case .head:
                let useWhite = isDome && usesStarterMilkSurface(skin, mark)
                if mark.clipToBib, let bib = bib {
                    if useWhite {
                        if bibPathWhite == nil {
                            bibPathWhite = polyline(bib.points, closed: true) { t.mapRelative($0, skull: false, whiteSurface: true) }
                        }
                    } else if bibPathNormal == nil {
                        bibPathNormal = polyline(bib.points, closed: true) { t.mapRelative($0, skull: false, whiteSurface: false) }
                    }
                    markPaths[idx] = polyline(mark.points, closed: !mark.stroke) { pt in
                        var local = pt
                        let lowerRim = min(1, max(0, (pt.y - 20) / 6))
                        local.x *= 1 - 0.5 * lowerRim * (1 - coverage)
                        if pt.y > 20 { local.y = 20 + (pt.y - 20) * (0.75 + 0.25 * coverage) }
                        return t.mapRelative(local, skull: false, whiteSurface: useWhite)
                    }
                } else {
                    markPaths[idx] = polyline(mark.points, closed: !mark.stroke) { t.mapRelative($0, skull: false, whiteSurface: useWhite) }
                }
                markColors[idx] = sc(mark.color, skin).cgColor
            default:
                break
            }
        }

        return HeadGeometryEntry(
            jawBodyPath: jawBodyPath,
            jawHeadPath: jawHeadPath,
            bibPathNormal: bibPathNormal,
            bibPathWhite: bibPathWhite,
            headRegions: headRegions,
            markPaths: markPaths,
            markColors: markColors
        )
    }

    private static func cachedHeadGeometry(skin: SkinSpec, yaw: CGFloat, pitch: CGFloat, tilt: CGFloat, coverage: CGFloat) -> HeadGeometryEntry {
        guard !skin.id.isEmpty else {
            return buildHeadGeometry(skin: skin, yaw: yaw, pitch: pitch, tilt: tilt, coverage: coverage)
        }
        let key = HeadGeometryKey(
            skinId: skin.id,
            srgb: usesSRGB(skin),
            headScale: skin.shape.headScale,
            cheekFullness: skin.shape.cheekFullness,
            isDome: skin.headSurface == .dome,
            regionCount: skin.regions.count,
            markCount: skin.marks.count,
            yaw: yaw,
            pitch: pitch,
            tilt: tilt,
            coverage: coverage
        )
        if let hit = headGeometryCache[key] { return hit }
        if headGeometryCache.count >= 24 { headGeometryCache.removeAll(keepingCapacity: true) }
        let entry = buildHeadGeometry(skin: skin, yaw: yaw, pitch: pitch, tilt: tilt, coverage: coverage)
        headGeometryCache[key] = entry
        return entry
    }

    private static func buildBodyGeometry(skin: SkinSpec, bodySquash: CGFloat, lieIntensity: CGFloat, bodyTilt: CGFloat) -> BodyGeometryEntry {
        let t = BodyTransform(bodyWidth: skin.shape.bodyWidth, bodySquash: bodySquash, lieIntensity: lieIntensity, bodyTilt: bodyTilt)
        var bodyRegions: [(path: CGPath, color: CGColor)] = []
        for region in skin.regions where region.space == .body {
            bodyRegions.append((polyline(region.flat, closed: true) { t.mapRelative($0) }, sc(region.fill, skin).cgColor))
        }
        var markPaths = [CGPath?](repeating: nil, count: skin.marks.count)
        var markColors = [CGColor?](repeating: nil, count: skin.marks.count)
        for (idx, mark) in skin.marks.enumerated() where mark.space == .body {
            markPaths[idx] = polyline(mark.points, closed: !mark.stroke) { t.mapRelative($0) }
            markColors[idx] = sc(mark.color, skin).cgColor
        }
        return BodyGeometryEntry(bodyRegions: bodyRegions, markPaths: markPaths, markColors: markColors)
    }

    private static func cachedBodyGeometry(skin: SkinSpec, bodySquash: CGFloat, lieIntensity: CGFloat, bodyTilt: CGFloat) -> BodyGeometryEntry {
        guard !skin.id.isEmpty else {
            return buildBodyGeometry(skin: skin, bodySquash: bodySquash, lieIntensity: lieIntensity, bodyTilt: bodyTilt)
        }
        let key = BodyGeometryKey(
            skinId: skin.id,
            srgb: usesSRGB(skin),
            bodyWidth: skin.shape.bodyWidth,
            regionCount: skin.regions.count,
            markCount: skin.marks.count,
            bodySquash: bodySquash,
            lieIntensity: lieIntensity,
            bodyTilt: bodyTilt
        )
        if let hit = bodyGeometryCache[key] { return hit }
        if bodyGeometryCache.count >= 24 { bodyGeometryCache.removeAll(keepingCapacity: true) }
        let entry = buildBodyGeometry(skin: skin, bodySquash: bodySquash, lieIntensity: lieIntensity, bodyTilt: bodyTilt)
        bodyGeometryCache[key] = entry
        return entry
    }

    /// Head-local point -> canvas, on the skin's head surface (dome / plane) or flat skull space.
    private static func headPoint(_ p: CGPoint, skull: Bool, skin: SkinSpec, head: CGPoint, physics: CatPhysics, whiteSurface: Bool = false) -> CGPoint {
        let rx = p.x / KuroRig.domeRadiusX
        let ry = p.y / KuroRig.domeRadiusY
        let radius = max(0, 1 - rx * rx - ry * ry)
        let surface = whiteSurface ? radius * radius * (3 - 2 * radius) : sqrt(radius)
        let depth: CGFloat = skin.headSurface == .dome ? KuroRig.domeDepth * surface : KuroRig.planeDepth
        var projected = skull ? p : projectHead3D(x: p.x, y: p.y, z: depth,
                                                  yawRad: physics.headYaw.value * KuroRig.yawPerUnit,
                                                  pitchRad: physics.headPitch.value * KuroRig.pitchPerUnit).pt
        let hs = skin.shape.headScale
        projected.x *= hs; projected.y *= hs
        let c = cos(physics.headTilt.value), s = sin(physics.headTilt.value)
        return CGPoint(x: head.x + projected.x*c - projected.y*s,
                       y: head.y + projected.x*s + projected.y*c)
    }
    private static func bodyPoint(_ p: CGPoint, skin: SkinSpec, seatX: CGFloat, seatY: CGFloat, physics: CatPhysics) -> CGPoint {
        let bw = skin.shape.bodyWidth
        let lie = max(0, min(1, physics.lieIntensity.value))
        let lieS = lie * lie * (3.0 - 2.0 * lie)
        let sy = physics.bodySquash.value * (1.0 - lieS * KuroRig.lieSquash)
        let sx = (1 + (1 - physics.bodySquash.value) * KuroRig.squashWiden) * (1.0 + lieS * KuroRig.lieWiden)
        let c = cos(physics.bodyTilt.value), s = sin(physics.bodyTilt.value)
        return CGPoint(x: seatX + p.x*bw*sx*c - p.y*sy*s,
                       y: seatY + p.x*bw*sx*s + p.y*sy*c)
    }
    private static func polyline(_ points: [CGPoint], closed: Bool, map: (CGPoint) -> CGPoint) -> CGMutablePath {
        let path = CGMutablePath()
        for (i, point) in points.enumerated() {
            let p = map(point)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        if closed { path.closeSubpath() }
        return path
    }
    private static func mappedPolyline(_ points: [CGPoint], closed: Bool) -> CGMutablePath {
        let path = CGMutablePath()
        for (i, p) in points.enumerated() {
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        if closed { path.closeSubpath() }
        return path
    }
    private static var airbrushStampCache: [UInt64: CGImage] = [:]

    private static func airbrushStampImage(color: SkinColor, srgb: Bool) -> CGImage? {
        let r8 = UInt64(max(0, min(255, Int((color.r * 255.0).rounded()))))
        let g8 = UInt64(max(0, min(255, Int((color.g * 255.0).rounded()))))
        let b8 = UInt64(max(0, min(255, Int((color.b * 255.0).rounded()))))
        let a8 = UInt64(max(0, min(255, Int((color.a * 255.0).rounded()))))
        let key: UInt64 = (srgb ? (1 << 32) : 0) | (a8 << 24) | (r8 << 16) | (g8 << 8) | b8
        if let cached = airbrushStampCache[key] { return cached }
        if airbrushStampCache.count >= 256 { airbrushStampCache.removeAll(keepingCapacity: true) }
        let cs = srgb ? srgbColorSpace : rgbColorSpace
        guard let bctx = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let r = color.r, g = color.g, b = color.b, a = color.a
        let colors: [CGColor] = [
            CGColor(colorSpace: cs, components: [r, g, b, a * 0.34]),
            CGColor(colorSpace: cs, components: [r, g, b, a * 0.16]),
            CGColor(colorSpace: cs, components: [r, g, b, 0.0])
        ].compactMap { $0 }
        guard colors.count == 3 else { return nil }
        if let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0.0, 0.45, 1.0]) {
            let center = CGPoint(x: 32.0, y: 32.0)
            bctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: 29.5, options: [])
        }
        guard let img = bctx.makeImage() else { return nil }
        airbrushStampCache[key] = img
        return img
    }

    /// Strokes get round caps, except tail-space strokes (bands around the tail) which are cut flat.
    private static func drawMark(in ctx: CGContext, _ mark: SkinMark, cap: CGLineCap = .round, srgb: Bool = false, map: (CGPoint) -> CGPoint) {
        guard !mark.points.isEmpty else { return }
        ctx.saveGState()
        let mapped = mark.points.map(map)
        let color = srgb ? mark.color.srgbNS : mark.color.ns
        let isSingleDot = mapped.count <= 1 || mapped.dropFirst().allSatisfy {
            hypot($0.x - mapped[0].x, $0.y - mapped[0].y) < 0.001
        }
        if !mark.stroke {
            if mapped.count == 1 {
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: CGRect(x: mapped[0].x - 1.0, y: mapped[0].y - 1.0, width: 2.0, height: 2.0))
                ctx.restoreGState()
                return
            }
            if mapped.count == 2 {
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(1.0)
                ctx.setLineCap(.round)
                ctx.move(to: mapped[0]); ctx.addLine(to: mapped[1]); ctx.strokePath()
                ctx.restoreGState()
                return
            }
            let path = mappedPolyline(mapped, closed: true)
            ctx.setFillColor(color.cgColor); ctx.addPath(path); ctx.fillPath()
            ctx.restoreGState()
            return
        }

        let baseW = mark.width > 0 ? mark.width : 2.0
        if mark.brush == .airbrush {
            let radius = max(2.2, baseW * 1.15)
            let stepDist = max(1.4, radius * 0.34)
            let drawR = radius * (32.0 / 29.5)
            if let stampImg = airbrushStampImage(color: mark.color, srgb: srgb) {
                let stamp: (CGPoint) -> Void = { pt in
                    ctx.draw(stampImg, in: CGRect(x: pt.x - drawR, y: pt.y - drawR, width: drawR * 2.0, height: drawR * 2.0))
                }
                if mapped.count == 1 {
                    stamp(mapped[0])
                } else {
                    var carry: CGFloat = 0
                    stamp(mapped[0])
                    for i in 1..<mapped.count {
                        let p0 = mapped[i - 1], p1 = mapped[i]
                        let seg = hypot(p1.x - p0.x, p1.y - p0.y)
                        if seg < 0.001 { continue }
                        var d = stepDist - carry
                        while d <= seg {
                            let t = d / seg
                            stamp(CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
                            d += stepDist
                        }
                        carry = seg - (d - stepDist)
                    }
                }
            }
            ctx.restoreGState()
            return
        }

        if mark.brush == .soft || mark.brush == .smudge {
            let soft = max(0, min(1, mark.softness))
            let passes: [(mul: CGFloat, a: CGFloat)] = mark.brush == .smudge
                ? [(1.0 + soft * 1.25, 0.12), (1.0 + soft * 0.72, 0.18), (1.0 + soft * 0.25, 0.28), (0.68, 0.42)]
                : [(1.0 + soft * 1.15, 0.14), (1.0 + soft * 0.65, 0.24), (1.0 + soft * 0.22, 0.38), (0.72, 0.62)]
            if isSingleDot {
                let p0 = mapped[0]
                for pass in passes {
                    let r = max(0.3, baseW * pass.mul * 0.5)
                    ctx.setFillColor(mark.color.withAlpha(pass.a, srgb: srgb).cgColor)
                    ctx.fillEllipse(in: CGRect(x: p0.x - r, y: p0.y - r, width: r * 2, height: r * 2))
                }
                ctx.restoreGState()
                return
            }
            let path = mappedPolyline(mapped, closed: false)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            for pass in passes {
                ctx.setStrokeColor(mark.color.withAlpha(pass.a, srgb: srgb).cgColor)
                ctx.setLineWidth(max(0.6, baseW * pass.mul))
                ctx.addPath(path)
                ctx.strokePath()
            }
            ctx.restoreGState()
            return
        }

        if isSingleDot {
            if cap == .round {
                let p0 = mapped[0]
                let r = baseW * 0.5
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: CGRect(x: p0.x - r, y: p0.y - r, width: baseW, height: baseW))
            }
            ctx.restoreGState()
            return
        }

        let path = mappedPolyline(mapped, closed: false)
        ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(baseW)
        ctx.setLineCap(cap); ctx.setLineJoin(.round); ctx.addPath(path); ctx.strokePath()
        ctx.restoreGState()
    }
    private static func drawRegion(in ctx: CGContext, _ region: SkinRegion, srgb: Bool = false, map: (CGPoint) -> CGPoint) {
        ctx.setFillColor((srgb ? region.fill.srgbNS : region.fill.ns).cgColor)
        ctx.addPath(polyline(region.flat, closed: true, map: map))
        ctx.fillPath()
    }

    // MARK: - Tail

    private struct TailCurve {
        let root: CGPoint, c1: CGPoint, c2: CGPoint, tip: CGPoint, thickness: CGFloat
        /// Tail space: x = 0 (root) .. 100 (tip) along the curve, y = offset along the left-hand normal.
        func at(_ p: CGPoint) -> CGPoint {
            let t = max(0, min(1, p.x / 100))
            let u = 1-t
            let q = CGPoint(x: u*u*u*root.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*tip.x,
                            y: u*u*u*root.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*tip.y)
            let dx = 3*u*u*(c1.x-root.x)+6*u*t*(c2.x-c1.x)+3*t*t*(tip.x-c2.x)
            let dy = 3*u*u*(c1.y-root.y)+6*u*t*(c2.y-c1.y)+3*t*t*(tip.y-c2.y)
            let length = max(0.001, hypot(dx,dy)), n = p.y * thickness
            return CGPoint(x: q.x + -dy/length*n, y: q.y + dx/length*n)
        }
    }

    static func tailCurve(_ physics: CatPhysics)
        -> (root: CGPoint, control1: CGPoint, control2: CGPoint, tip: CGPoint) {
        let seatX = CatPhysics.seatAnchor.x + physics.bodyShiftX.value
        let scruff = max(0, min(1, physics.scruffDrag.value))
        let lie = max(0, min(1, physics.lieIntensity.value))
        let lieS = lie * lie * (3.0 - 2.0 * lie)
        let seatY = CatPhysics.seatAnchor.y - scruff * 22.0 + lieS * 10.0
        let c = tailCurve(seatX: seatX, seatY: seatY, physics: physics, skin: CatSettings.shared.activeSkin)
        return (c.root, c.c1, c.c2, c.tip)
    }

    private static func tailCurve(seatX: CGFloat, seatY: CGFloat, physics: CatPhysics, skin: SkinSpec) -> TailCurve {
        let p = physics.tailPhase
        let hunt = max(0, min(1, physics.huntIntensity.value))
        let agility = max(0, min(1, physics.tailAgility.value))
        let lie = max(0, min(1, physics.lieIntensity.value))
        let lieS = lie * lie * (3.0 - 2.0 * lie)
        let wag1 = sin(p) * (8.0 + hunt * 5.5 + agility * 4.0)
        let wag2 = cos(p * 1.3) * (6.0 + hunt * 4.5 + agility * 3.5)
        // Tail drops lower & swishes tautly when stalking/hunting!
        let huntDrop = hunt * 14.0
        let bw = skin.shape.bodyWidth, tl = skin.shape.tailLength
        let shift: CGFloat = bw == 1 ? 0 : 34 * bw - 34   // tail root stays on the (wider/narrower) hip

        // Signature low sweep out to the right, then playful upward curl at the tip!
        let tailDY = skin.shape.tailRootY
        let baseRoot = CGPoint(x: seatX + 34 + shift, y: seatY - 6 + tailDY)
        let reach = max(0, min(1, physics.tailTyping.value))
        let target = physics.tailTip.point
        let flickScale = (1.0 - reach) * (1.0 - lieS)
        let fx = physics.tailFlick.point.x * flickScale
        let fy = physics.tailFlick.point.y * flickScale
        let curl = physics.tailCurl.value * flickScale
        var baseC1 = CGPoint(x: seatX + 64 + shift + 12 * reach + fx * 0.25, y: seatY + 2 + tailDY + wag1 * 0.35 + huntDrop * 0.4 - 18 * reach + fy * 0.22 + curl * 0.35)
        var idleC2 = CGPoint(x: seatX + 66 + wag2 * 0.4 + shift + fx * 0.65 - curl * 0.45, y: seatY - 26 + tailDY + wag1 * 0.7 + huntDrop + fy * 0.60 - curl * 0.55)
        var idleTip = CGPoint(x: seatX + 91 + wag2 * 0.5 + shift + fx, y: seatY - 30 + tailDY + wag1 * 0.85 + huntDrop + fy)
        if tl != 1 {
            baseC1 = CGPoint(x: around(baseC1.x, baseRoot.x, tl), y: around(baseC1.y, baseRoot.y, tl))
            idleC2 = CGPoint(x: around(idleC2.x, baseRoot.x, tl), y: around(idleC2.y, baseRoot.y, tl))
            idleTip = CGPoint(x: around(idleTip.x, baseRoot.x, tl), y: around(idleTip.y, baseRoot.y, tl))
        }
        let baseC2 = CGPoint(x: idleC2.x + (target.x + 24 - idleC2.x) * reach, y: idleC2.y + (target.y - 30 - idleC2.y) * reach)
        let baseTip = CGPoint(x: idleTip.x + (target.x - idleTip.x) * reach, y: idleTip.y + (target.y - idleTip.y) * reach)

        // When curling up to sleep, tail sweeps smoothly around the front to wrap cozily around the cat ball!
        let sleepWag = sin(p * 0.6) * 2.0
        let wrapRoot = CGPoint(x: seatX + 40 + shift, y: seatY - 2)
        let wrapC1 = CGPoint(x: seatX + 54 + shift, y: seatY + 13)
        let wrapC2 = CGPoint(x: seatX + 14, y: seatY + 17)
        let wrapTip = CGPoint(x: seatX - 28, y: seatY + 8 + sleepWag)

        let root = CGPoint(x: baseRoot.x + (wrapRoot.x - baseRoot.x) * lieS, y: baseRoot.y + (wrapRoot.y - baseRoot.y) * lieS)
        let c1 = CGPoint(x: baseC1.x + (wrapC1.x - baseC1.x) * lieS, y: baseC1.y + (wrapC1.y - baseC1.y) * lieS)
        let c2 = CGPoint(x: baseC2.x + (wrapC2.x - baseC2.x) * lieS, y: baseC2.y + (wrapC2.y - baseC2.y) * lieS)
        let tip = CGPoint(x: baseTip.x + (wrapTip.x - baseTip.x) * lieS, y: baseTip.y + (wrapTip.y - baseTip.y) * lieS)
        return TailCurve(root: root, c1: c1, c2: c2, tip: tip, thickness: skin.shape.tailThickness)
    }

    private static func drawClampedPartGradient(
        in ctx: CGContext,
        _ g: SkinPartGradient,
        start: CGPoint,
        end: CGPoint,
        srgb: Bool = false
    ) {
        if hypot(end.x - start.x, end.y - start.y) < 1.0 {
            ctx.setFillColor((srgb ? g.to.srgbNS : g.to.ns).cgColor)
            ctx.fill(ctx.boundingBoxOfClipPath)
            return
        }
        if let grad = cachedPartGradient(g, srgb: srgb) {
            ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        } else {
            ctx.setFillColor((srgb ? g.to.srgbNS : g.to.ns).cgColor)
            ctx.fill(ctx.boundingBoxOfClipPath)
        }
    }

    private static func drawTail(in ctx: CGContext, seatX: CGFloat, seatY: CGFloat, physics: CatPhysics, skin: SkinSpec, outlineOnly: Bool = false) {
        let srgb = usesSRGB(skin)
        let curve = tailCurve(seatX: seatX, seatY: seatY, physics: physics, skin: skin)
        let awakeTailWidth = build(skin).tailWidth * skin.shape.tailThickness
        let lie = max(0, min(1, physics.lieIntensity.value))
        let lieS = lie * lie * (3.0 - 2.0 * lie)
        let sharedSleep = ["builtin:0", "builtin:1", "builtin:2", "builtin:3"].contains(skin.id) ? lieS : 0
        let width = awakeTailWidth + (standardBuild.tailWidth - awakeTailWidth) * sharedSleep

        ctx.saveGState()
        if outlineOnly {
            ctx.setStrokeColor(blackOutlineColor.cgColor)
            ctx.setLineWidth(width + blackOutlineWidth * 2.0)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.move(to: curve.root)
            ctx.addCurve(to: curve.tip, control1: curve.c1, control2: curve.c2)
            ctx.strokePath()
            ctx.restoreGState()
            return
        }
        let tailPath = CGMutablePath()
        tailPath.move(to: curve.root)
        tailPath.addCurve(to: curve.tip, control1: curve.c1, control2: curve.c2)
        let tailLine: CGPath? = tailPath
        if let tailGrad = skin.partGradients["tail"] {
            let strokedTail = tailPath.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 2)
            ctx.saveGState()
            ctx.addPath(strokedTail)
            ctx.clip()
            drawClampedPartGradient(in: ctx, tailGrad, start: curve.root, end: curve.tip, srgb: srgb)
            ctx.restoreGState()
        } else {
            ctx.setStrokeColor(sc(skin.palette.tail, skin).cgColor)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(tailPath)
            ctx.strokePath()
        }
        // Crisp upper separation rim on wrapped sleeping tail so it stands out cleanly against the curled torso!
        if lieS > 0.35 {
            let rAlpha = min(1.0, (lieS - 0.35) / 0.45) * 0.72
            ctx.saveGState()
            ctx.setStrokeColor(sc(skin.palette.crease, rAlpha, skin).cgColor)
            ctx.setLineWidth(1.45)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: curve.root.x - 4, y: curve.root.y - 3))
            ctx.addCurve(
                to: CGPoint(x: curve.tip.x + 2, y: curve.tip.y - 4.5),
                control1: CGPoint(x: curve.c1.x - 6, y: curve.c1.y - 5.5),
                control2: CGPoint(x: curve.c2.x, y: curve.c2.y - 5.5)
            )
            ctx.strokePath()
            ctx.restoreGState()
        }
        if skin.hasPartArt(.tail) || skin.palette.tailTip != nil, let line = tailLine {
            // Everything below lands only on the tail's own pixels.
            ctx.saveGState()
            ctx.addPath(line.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10))
            ctx.clip()
            let map: (CGPoint) -> CGPoint = { curve.at($0) }
            for region in skin.regions where region.space == .tail { drawRegion(in: ctx, region, srgb: srgb, map: map) }
            if let tipColor = skin.palette.tailTip {
                // Last 22% of the tail: de Casteljau split at t = 0.78, stroked with the tail width.
                let t: CGFloat = 0.78, u = 1 - t
                func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: u*a.x + t*b.x, y: u*a.y + t*b.y) }
                let a = lerp(curve.root, curve.c1), b = lerp(curve.c1, curve.c2), q = lerp(curve.c2, curve.tip)
                let d = lerp(a, b), e = lerp(b, q), s = lerp(d, e)
                ctx.setStrokeColor(sc(tipColor, skin).cgColor)
                ctx.setLineWidth(width + 2)
                ctx.setLineCap(.round)
                ctx.move(to: s)
                ctx.addCurve(to: curve.tip, control1: e, control2: q)
                ctx.strokePath()
            }
            for mark in skin.marks where mark.space == .tail { drawMark(in: ctx, mark, cap: .butt, srgb: srgb, map: map) }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    // MARK: - Unified C1-Continuous Cat Silhouette (Crown -> Cheeks -> Plush Neck -> Pear Hips)

    private static func drawUnifiedSilhouette(
        in ctx: CGContext,
        seatX: CGFloat,
        seatY: CGFloat,
        headCenter: CGPoint,
        breath: CGFloat,
        physics: CatPhysics,
        skin: SkinSpec,
        outlineOnly: Bool = false
    ) {
        let bd = build(skin)
        let pal = skin.palette
        let yaw = physics.headYaw.value
        let pitch = physics.headPitch.value
        let hTilt = physics.headTilt.value
        let bTilt = physics.bodyTilt.value
        let hs = skin.shape.headScale, bw = skin.shape.bodyWidth

        let cH = cos(hTilt), sH = sin(hTilt)
        func H(_ lx: CGFloat, _ ly: CGFloat) -> CGPoint {
            let x = lx * hs, y = ly * hs
            return CGPoint(
                x: headCenter.x + x * cH - y * sH,
                y: headCenter.y + x * sH + y * cH
            )
        }

        let cB = cos(bTilt), sB = sin(bTilt)
        let lie = max(0, min(1, physics.lieIntensity.value))
        let lieS = lie * lie * (3.0 - 2.0 * lie)
        let sy = physics.bodySquash.value * (1.0 - lieS * KuroRig.lieSquash)
        let sx = (1.0 + (1.0 - physics.bodySquash.value) * KuroRig.squashWiden) * (1.0 + lieS * KuroRig.lieWiden)
        func B(_ lx: CGFloat, _ ly: CGFloat) -> CGPoint {
            let rx = lx * bw * sx
            let ry = ly * sy
            return CGPoint(
                x: seatX + rx * cB - ry * sB,
                y: seatY + rx * sB + ry * cB
            )
        }

        let sharedSleep = ["builtin:0", "builtin:1", "builtin:2", "builtin:3"].contains(skin.id) ? lieS : 0
        func sleepShape(_ awake: CGFloat, _ classic: CGFloat) -> CGFloat {
            awake + (classic - awake) * sharedSleep
        }

        let cheekShift = yaw * 3.0
        let crownDrop = pitch * 2.0
        let cheekHalfW: CGFloat = sleepShape(bd.cheekHalfW * skin.shape.cheekFullness, standardBuild.cheekHalfW)
        let crownCtrlW: CGFloat = sleepShape(bd.crownCtrlW, standardBuild.crownCtrlW)
        let crownBaseY: CGFloat = sleepShape(bd.crownBaseY, standardBuild.crownBaseY)
        let cheekY: CGFloat = sleepShape(bd.cheekY, standardBuild.cheekY)
        let neckPinchX: CGFloat = sleepShape(bd.neckPinchX, standardBuild.neckPinchX)
        let neckCtrlY: CGFloat = sleepShape(bd.neckCtrlY, standardBuild.neckCtrlY)
        let hipHalfW: CGFloat = sleepShape(bd.hipHalfW, standardBuild.hipHalfW)
        let waistCtrlW: CGFloat = sleepShape(bd.waistCtrlW, standardBuild.waistCtrlW)
        let waistCtrlY: CGFloat = sleepShape(bd.waistCtrlY, standardBuild.waistCtrlY)
        let botOuterW: CGFloat = sleepShape(bd.botOuterW, standardBuild.botOuterW)
        let botInnerW: CGFloat = sleepShape(bd.botInnerW, standardBuild.botInnerW)
        let botHalfW: CGFloat = sleepShape(bd.botHalfW, standardBuild.botHalfW)
        let leftCheekX: CGFloat = -cheekHalfW + cheekShift * 0.4
        let rightCheekX: CGFloat = cheekHalfW + cheekShift * 0.4

        // ONE single tangent-continuous closed cubic Bezier path — mathematically impossible to form any ledge or protrusion!
        let crown  = H(cheekShift * 0.2, crownBaseY + crownDrop)
        let rCheek = H(rightCheekX, cheekY)
        let rHip   = B(hipHalfW, -14)
        let rBot   = B(botHalfW, 12)
        let lBot   = B(-botHalfW, 12)
        let lHip   = B(-hipHalfW, -14)
        let lCheek = H(leftCheekX, cheekY)

        let cheekCtrlTopY: CGFloat = sleepShape(bd.cheekCtrlTopY, standardBuild.cheekCtrlTopY)
        let nw = skin.shape.neckWidth
        let neckCenter = cheekShift * 0.4
        let rNeckX = neckCenter + (rightCheekX - neckPinchX - neckCenter) * nw
        let lNeckX = neckCenter + (leftCheekX + neckPinchX - neckCenter) * nw
        let neckWaistW = waistCtrlW * (1.0 + (nw - 1.0) * 0.32)
        let path = CGMutablePath()
        path.move(to: crown)
        path.addCurve(to: rCheek, control1: H(crownCtrlW + cheekShift * 0.3, crownBaseY + crownDrop), control2: H(rightCheekX + 1.5, cheekCtrlTopY))
        path.addCurve(to: rHip,   control1: H(rNeckX, neckCtrlY), control2: B(neckWaistW, waistCtrlY + breath * 0.5))
        path.addCurve(to: rBot,   control1: B(botOuterW, 5), control2: B(botInnerW, 12))
        path.addLine(to: lBot)
        path.addCurve(to: lHip,   control1: B(-botInnerW, 12), control2: B(-botOuterW, 5))
        path.addCurve(to: lCheek, control1: B(-neckWaistW, waistCtrlY + breath * 0.5), control2: H(lNeckX, neckCtrlY))
        path.addCurve(to: crown,  control1: H(leftCheekX - 1.5, cheekCtrlTopY), control2: H(-crownCtrlW + cheekShift * 0.3, crownBaseY + crownDrop))
        path.closeSubpath()

        let stagger = skin.shape.pawStagger
        let hindW: CGFloat = sleepShape(bd.hindW, standardBuild.hindW)
        let leftHindX: CGFloat = sleepShape(bw == 1 ? bd.hindLeftX : (bd.hindLeftX + bd.hindW * 0.5) * bw - bd.hindW * 0.5, standardBuild.hindLeftX)
        let rightHindX: CGFloat = sleepShape(bw == 1 ? bd.hindRightX : (bd.hindRightX + bd.hindW * 0.5) * bw - bd.hindW * 0.5, standardBuild.hindRightX)
        let leftHindY: CGFloat = sleepShape(bd.hindLeftY, standardBuild.hindLeftY)
        let leftHindH: CGFloat = sleepShape(bd.hindLeftH, standardBuild.hindLeftH)
        let rightHindY: CGFloat = sleepShape(bd.hindLeftY + (bd.hindStaggerY - bd.hindLeftY) * stagger, standardBuild.hindStaggerY)
        let rightHindH: CGFloat = sleepShape(bd.hindLeftH + (bd.hindStaggerH - bd.hindLeftH) * stagger, standardBuild.hindStaggerH)
        let rightTucked = physics.hindFootActive.value < 0.35

        if outlineOnly {
            ctx.saveGState()
            ctx.setStrokeColor(blackOutlineColor.cgColor)
            ctx.setLineWidth(blackOutlineWidth * 2.0)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.translateBy(x: seatX, y: seatY)
            ctx.rotate(by: bTilt)
            ctx.scaleBy(x: sx, y: sy)
            ctx.strokeEllipse(in: CGRect(x: leftHindX, y: leftHindY, width: hindW, height: leftHindH))
            if rightTucked {
                ctx.strokeEllipse(in: CGRect(x: rightHindX, y: rightHindY, width: hindW, height: rightHindH))
            }
            ctx.restoreGState()
            return
        }

        let partSpaces: [SkinSpace] = [.head, .skull, .body]
        let hasRegions = skin.regions.contains { partSpaces.contains($0.space) }
        let hasMarks = skin.marks.contains { partSpaces.contains($0.space) }

        let srgb = usesSRGB(skin)
        let hasHeadBody = pal.headBody != nil && pal.headBody != pal.body
        ctx.saveGState()
        if pal.bodyShade == nil {
            ctx.setFillColor(sc(pal.body, skin).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            if (skin.builtIn && skin.id == "builtin:3") || (!skin.builtIn && skin.author == "KuroCat" && skin.headSurface == .dome && pal.body != pal.earOuter && !skin.marks.isEmpty) {
                // Overlap the matching fur colors at the ear/crown join so the
                // white torso underpaint cannot leave an antialiased seam.
                let join = CGMutablePath()
                join.move(to: lCheek)
                join.addCurve(to: crown, control1: H(leftCheekX - 1.5, cheekCtrlTopY), control2: H(-crownCtrlW + cheekShift * 0.3, crownBaseY + crownDrop))
                join.addCurve(to: rCheek, control1: H(crownCtrlW + cheekShift * 0.3, crownBaseY + crownDrop), control2: H(rightCheekX + 1.5, cheekCtrlTopY))
                ctx.setStrokeColor(sc(pal.earOuter, skin).cgColor); ctx.setLineWidth(1.0); ctx.setLineCap(.round)
                ctx.addPath(join); ctx.strokePath()
            }
        }
        if pal.bodyShade != nil || hasHeadBody || skin.partGradients["body"] != nil || skin.partGradients["head"] != nil || skin.colorpoint || hasRegions || hasMarks {
            ctx.saveGState(); ctx.addPath(path); ctx.clip()

            if let shade = pal.bodyShade, let grad = cachedBodyShadeGradient(body: pal.body, shade: shade, srgb: srgb) {
                // Warm oat-milk cream gradient + soft toasted back shading
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: seatX, y: headCenter.y - 34),
                    end: CGPoint(x: seatX, y: seatY + 18),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }

            let needsHeadGeo = hasHeadBody
                || skin.partGradients["body"] != nil
                || skin.partGradients["head"] != nil
                || hasRegions
                || hasMarks
            let overlap = min(1, abs(yaw) * max(0, pitch))
            let coverage = overlap * overlap * (3 - 2 * overlap)
            let headGeo: HeadGeometryEntry? = needsHeadGeo
                ? cachedHeadGeometry(skin: skin, yaw: yaw, pitch: pitch, tilt: hTilt, coverage: coverage)
                : nil

            if let bodyGrad = skin.partGradients["body"], let jawBodyPath = headGeo?.jawBodyPath {
                ctx.saveGState()
                ctx.translateBy(x: headCenter.x, y: headCenter.y)
                ctx.addPath(jawBodyPath)
                ctx.clip()
                ctx.translateBy(x: -headCenter.x, y: -headCenter.y)
                drawClampedPartGradient(in: ctx, bodyGrad, start: CGPoint(x: seatX, y: seatY - 78), end: CGPoint(x: seatX, y: seatY + 16), srgb: srgb)
                ctx.restoreGState()
            }

            if hasHeadBody, let headBody = pal.headBody, let jawHeadPath = headGeo?.jawHeadPath {
                ctx.saveGState()
                ctx.translateBy(x: headCenter.x, y: headCenter.y)
                ctx.addPath(jawHeadPath)
                ctx.clip()
                ctx.translateBy(x: -headCenter.x, y: -headCenter.y)
                ctx.setFillColor(sc(headBody, skin).cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }

            if let headGrad = skin.partGradients["head"], let jawHeadPath = headGeo?.jawHeadPath {
                ctx.saveGState()
                ctx.translateBy(x: headCenter.x, y: headCenter.y)
                ctx.addPath(jawHeadPath)
                ctx.clip()
                ctx.translateBy(x: -headCenter.x, y: -headCenter.y)
                drawClampedPartGradient(in: ctx, headGrad, start: CGPoint(x: headCenter.x, y: headCenter.y - 44), end: CGPoint(x: headCenter.x, y: headCenter.y + 40), srgb: srgb)
                ctx.restoreGState()
            }

            if let point = pal.points {
                let mid = pal.pointsMid ?? point
                let yawRad = yaw * KuroRig.yawPerUnit
                let pitchRad = pitch * KuroRig.pitchPerUnit
                let pointGrads = cachedPointsGradients(point: point, mid: mid, srgb: srgb)
                ctx.saveGState()
                ctx.translateBy(x: headCenter.x, y: headCenter.y)
                ctx.rotate(by: hTilt)
                if hs != 1 { ctx.scaleBy(x: hs, y: hs) }

                // 2.5D Rotating Seal-Point "挖煤" Face Mask (layered soft mocha halo + velvety seal-brown muzzle!)
                let maskCenter = projectHead3D(x: 0, y: 3.0, z: 27.0, yawRad: yawRad, pitchRad: pitchRad).pt
                let maskScaleX = max(0.76, cos(yawRad * 0.7))
                let maskScaleY = max(0.82, cos(pitchRad * 0.7))

                // Layer 1: Soft wide eye-and-cheek mocha mask halo (startRadius: 0 so there is NEVER a center hole!)
                ctx.saveGState()
                ctx.translateBy(x: maskCenter.x, y: maskCenter.y)
                ctx.scaleBy(x: maskScaleX * 1.24, y: maskScaleY * 0.88)
                if let maskGrad = pointGrads.mask {
                    ctx.drawRadialGradient(
                        maskGrad,
                        startCenter: .zero, startRadius: 0,
                        endCenter: .zero, endRadius: 31.5,
                        options: [.drawsBeforeStartLocation]
                    )
                }
                ctx.restoreGState()

                // Layer 2: Soft warm cocoa muzzle depth below eyes
                let muzzleCenter = projectHead3D(x: 0, y: 7.5, z: 28.0, yawRad: yawRad, pitchRad: pitchRad).pt
                ctx.saveGState()
                ctx.translateBy(x: muzzleCenter.x, y: muzzleCenter.y)
                ctx.scaleBy(x: maskScaleX * 1.04, y: maskScaleY * 0.76)
                if let muzGrad = pointGrads.muzzle {
                    ctx.drawRadialGradient(
                        muzGrad,
                        startCenter: .zero, startRadius: 0,
                        endCenter: .zero, endRadius: 19.5,
                        options: [.drawsBeforeStartLocation]
                    )
                }
                ctx.restoreGState()
                ctx.restoreGState()
            }

            if let headGeo {
                let needsBodyGeo = skin.regions.contains { $0.space == .body } || skin.marks.contains { $0.space == .body }
                let bodyGeo: BodyGeometryEntry? = needsBodyGeo
                    ? cachedBodyGeometry(skin: skin, bodySquash: physics.bodySquash.value, lieIntensity: physics.lieIntensity.value, bodyTilt: bTilt)
                    : nil

                // Curve regions: body regions below jawline first, then skull/head regions above jawline.
                if let bodyGeo, !bodyGeo.bodyRegions.isEmpty, let jawBodyPath = headGeo.jawBodyPath {
                    ctx.saveGState()
                    ctx.translateBy(x: headCenter.x, y: headCenter.y)
                    ctx.addPath(jawBodyPath)
                    ctx.clip()
                    ctx.translateBy(x: seatX - headCenter.x, y: seatY - headCenter.y)
                    for item in bodyGeo.bodyRegions {
                        ctx.setFillColor(item.color)
                        ctx.addPath(item.path)
                        ctx.fillPath()
                    }
                    ctx.restoreGState()
                }
                if !headGeo.headRegions.isEmpty, let jawHeadPath = headGeo.jawHeadPath {
                    ctx.saveGState()
                    ctx.translateBy(x: headCenter.x, y: headCenter.y)
                    ctx.addPath(jawHeadPath)
                    ctx.clip()
                    for item in headGeo.headRegions {
                        ctx.setFillColor(item.color)
                        ctx.addPath(item.path)
                        ctx.fillPath()
                    }
                    ctx.restoreGState()
                }

                func drawCachedMark(path: CGPath, color: CGColor, stroke: Bool, width: CGFloat) {
                    if !stroke {
                        ctx.setFillColor(color)
                        ctx.addPath(path)
                        ctx.fillPath()
                    } else {
                        ctx.setStrokeColor(color)
                        ctx.setLineWidth(width)
                        ctx.setLineCap(.round)
                        ctx.setLineJoin(.round)
                        ctx.addPath(path)
                        ctx.strokePath()
                    }
                }

                let isDome = skin.headSurface == .dome
                let headTx = HeadTransform(yaw: yaw, pitch: pitch, tilt: hTilt, headScale: skin.shape.headScale, isDome: isDome)
                let bodyTx = BodyTransform(bodyWidth: skin.shape.bodyWidth, bodySquash: physics.bodySquash.value, lieIntensity: lie, bodyTilt: bTilt)

                var usedBakedHeadMarks = false
                if skin.marks.count >= 16 {
                    let qYaw = (yaw * 40).rounded() / 40
                    let qPitch = (pitch * 40).rounded() / 40
                    let qTilt = (hTilt * 40).rounded() / 40
                    let qKey = HeadGeometryKey(
                        skinId: skin.id, srgb: srgb, headScale: skin.shape.headScale,
                        cheekFullness: skin.shape.cheekFullness, isDome: isDome,
                        regionCount: skin.regions.count, markCount: skin.marks.count,
                        yaw: qYaw, pitch: qPitch, tilt: qTilt,
                        coverage: (coverage * 20).rounded() / 20
                    )
                    if let baked = cachedHeadBakedMarks(
                        skin: skin, headGeo: headGeo, headTx: headTx,
                        geoKey: qKey, rasterScale: currentRasterScale(in: ctx).width,
                        coverageActive: coverage > 0, srgb: srgb
                    ) {
                        ctx.saveGState()
                        ctx.translateBy(x: headCenter.x, y: headCenter.y)
                        if let jawHeadPath = headGeo.jawHeadPath {
                            ctx.addPath(jawHeadPath)
                            ctx.clip()
                        }
                        ctx.translateBy(x: 0, y: baked.bounds.maxY + baked.bounds.minY)
                        ctx.scaleBy(x: 1, y: -1)
                        ctx.draw(baked.image, in: baked.bounds)
                        ctx.restoreGState()
                        usedBakedHeadMarks = true
                    }
                }

                for (idx, mark) in skin.marks.enumerated() {
                    if mark.clipToBib && coverage == 0 { continue }
                    let needsBrushRender = mark.stroke && (mark.brush != .round || mark.points.count <= 1)
                    switch mark.space {
                    case .body:
                        if let bodyGeo,
                           let jawBodyPath = headGeo.jawBodyPath,
                           let mPath = bodyGeo.markPaths[idx],
                           let mColor = bodyGeo.markColors[idx] {
                            ctx.saveGState()
                            ctx.translateBy(x: headCenter.x, y: headCenter.y)
                            ctx.addPath(jawBodyPath)
                            ctx.clip()
                            ctx.translateBy(x: seatX - headCenter.x, y: seatY - headCenter.y)
                            if needsBrushRender {
                                drawMark(in: ctx, mark, srgb: srgb, map: { bodyTx.mapRelative($0) })
                            } else {
                                drawCachedMark(path: mPath, color: mColor, stroke: mark.stroke, width: mark.width)
                            }
                            ctx.restoreGState()
                        }
                    case .skull, .head:
                        if usedBakedHeadMarks { break }
                        if let mPath = headGeo.markPaths[idx],
                           let mColor = headGeo.markColors[idx] {
                            ctx.saveGState()
                            ctx.translateBy(x: headCenter.x, y: headCenter.y)
                            let skipJawClip = shouldSkipJawHeadClip(mark)
                            if mark.space == .head && mark.clipToBib {
                                let useWhite = isDome && usesStarterMilkSurface(skin, mark)
                                if let bibPath = useWhite ? headGeo.bibPathWhite : headGeo.bibPathNormal {
                                    ctx.addPath(bibPath)
                                    ctx.clip()
                                }
                            } else if !skipJawClip, let jawHeadPath = headGeo.jawHeadPath {
                                ctx.addPath(jawHeadPath)
                                ctx.clip()
                            }
                            if needsBrushRender {
                                let isSkull = (mark.space == .skull)
                                drawMark(in: ctx, mark, srgb: srgb, map: { headTx.mapRelative($0, skull: isSkull) })
                            } else {
                                drawCachedMark(path: mPath, color: mColor, stroke: mark.stroke, width: mark.width)
                            }
                            ctx.restoreGState()
                        }
                    default:
                        break
                    }
                }
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()

        // Ultra-soft plush rim (the Siamese cream body; never a harsh dark outline)
        if let outline = pal.outline {
            ctx.saveGState()
            ctx.setStrokeColor(sc(outline, skin).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Tucked hind paws peeking softly along bottom edge
        ctx.saveGState()
        ctx.translateBy(x: seatX, y: seatY)
        ctx.rotate(by: bTilt)
        ctx.scaleBy(x: sx, y: sy)
        ctx.setFillColor(sc(pal.hindPaw ?? pal.paws, skin).cgColor)

        ctx.fillEllipse(in: CGRect(x: leftHindX, y: leftHindY, width: hindW, height: leftHindH))
        if rightTucked {
            ctx.fillEllipse(in: CGRect(x: rightHindX, y: rightHindY, width: hindW, height: rightHindH))
        }

        // Subtle bottom rim highlights on tucked haunches
        let rimColor = skin.colorpoint
            ? sc(pal.body, 0.55 * (1.0 - sharedSleep), skin)
            : sc(pal.crease, 0.58 * (1.0 - sharedSleep), skin)
        ctx.setStrokeColor(rimColor.cgColor)
        ctx.setLineWidth(1.3)
        ctx.setLineCap(.round)
        ctx.addArc(center: CGPoint(x: leftHindX + hindW * 0.5, y: leftHindY + leftHindH * 0.5), radius: 7.5, startAngle: 0.25, endAngle: .pi - 0.25, clockwise: false)
        ctx.strokePath()
        if rightTucked {
            ctx.addArc(center: CGPoint(x: rightHindX + hindW * 0.5, y: rightHindY + rightHindH * 0.5), radius: 7.5, startAngle: 0.25, endAngle: .pi - 0.25, clockwise: false)
            ctx.strokePath()
        }
        if let pads = pal.pawPads {
            ctx.setFillColor(sc(pads, skin).cgColor)
            for side in 0..<(rightTucked ? 2 : 1) {
                let cx = (side == 1 ? rightHindX : leftHindX) + hindW * 0.5
                let cy = side == 1 ? rightHindY + rightHindH * 0.5 : leftHindY + leftHindH * 0.5
                ctx.fillEllipse(in: CGRect(x: cx - 2.7, y: cy + 1.6 - 1.9, width: 5.4, height: 3.8))
                for tx: CGFloat in [-3.4, 0, 3.4] {
                    let ty = cy - 1.7 - (tx == 0 ? 0.8 : 0)
                    ctx.fillEllipse(in: CGRect(x: cx + tx - 1.25, y: ty - 1.1, width: 2.5, height: 2.2))
                }
            }
        }
        ctx.restoreGState()
    }

    private static func coatMarkPoint(_ p: CGPoint, headSurface: Bool, skull: Bool, coat: CatCoatTheme, seatX: CGFloat, seatY: CGFloat,
                                      head: CGPoint, physics: CatPhysics, whiteSurface: Bool = false) -> CGPoint {
        let skin = SkinSpec.builtIn(coat)
        if headSurface {
            return headPoint(p, skull: skull, skin: skin, head: head, physics: physics, whiteSurface: whiteSurface)
        }
        return bodyPoint(p, skin: skin, seatX: seatX, seatY: seatY, physics: physics)
    }
    // MARK: - 3rd Key Hind Foot Easter Egg

    private static func drawHindFoot(in ctx: CGContext, seatX: CGFloat, seatY: CGFloat, physics: CatPhysics, skin: SkinSpec, outlineOnly: Bool = false) {
        let hlRX = skin.shape.hindLegRootX
        let hlRY = skin.shape.hindLegRootY
        let hlW = skin.shape.hindLegWidth
        let hlReach = skin.shape.hindLegReach
        let hip = CGPoint(x: seatX + 26 * skin.shape.bodyWidth + hlRX, y: seatY + 2 + hlRY)
        let rawT = physics.hindFoot.point
        let target = CGPoint(
            x: hip.x + (rawT.x - hip.x) * hlReach,
            y: hip.y + (rawT.y - hip.y) * hlReach
        )
        let mid = CGPoint(
            x: (hip.x + target.x) * 0.5 + 10 * hlReach,
            y: (hip.y + target.y) * 0.5 - 8 * hlReach
        )

        drawLimb(
            in: ctx,
            start: hip,
            control: mid,
            end: target,
            startWidth: 15.0 * hlW,
            endWidth: 12.0 * hlW,
            outlineOnLeftSide: true,
            outlineAlpha: 0.85 * physics.hindFootActive.value,
            skin: skin,
            outlineOnly: outlineOnly
        )
    }

    // MARK: - 2.5D Spherical Head Projection Helper

    /// Projects a 3D point on the cat's head ellipsoid rotated by (yawRad, pitchRad)
    /// into 2D head-local coordinates — creating true Live2D-style 2.5D head turning!
    private static func projectHead3D(
        x: CGFloat, y: CGFloat, z: CGFloat,
        yawRad: CGFloat, pitchRad: CGFloat
    ) -> (pt: CGPoint, z: CGFloat) {
        // 1. Yaw around Y axis (positive yaw = turning right toward viewer's right)
        let cy = cos(yawRad)
        let sy = sin(yawRad)
        let x1 = x * cy + z * sy
        let z1 = -x * sy + z * cy

        // 2. Pitch around X axis (positive pitch = nodding down)
        let cp = cos(pitchRad)
        let sp = sin(pitchRad)
        let y2 = y * cp + z1 * sp
        let z2 = -y * sp + z1 * cp

        return (CGPoint(x: x1, y: y2), z2)
    }

    // MARK: - 2.5D Ears Layer (drawn behind unified silhouette so seal-point ears emerge organically!)

    private static func drawEarsLayer(
        in ctx: CGContext,
        center: CGPoint,
        physics: CatPhysics,
        skin: SkinSpec,
        outlineOnly: Bool = false
    ) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: physics.headTilt.value)
        if skin.shape.headScale != 1 { ctx.scaleBy(x: skin.shape.headScale, y: skin.shape.headScale) }

        let yawRad = physics.headYaw.value * KuroRig.yawPerUnit
        let pitchRad = physics.headPitch.value * KuroRig.pitchPerUnit
        let fold = physics.earFold.value
        let twitch = physics.earTwitch.value * 0.045

        drawEar3D(in: ctx, isLeft: true, yawRad: yawRad, pitchRad: pitchRad, fold: fold, twitch: twitch, skin: skin, outlineOnly: outlineOnly)
        drawEar3D(in: ctx, isLeft: false, yawRad: yawRad, pitchRad: pitchRad, fold: fold, twitch: -twitch, skin: skin, outlineOnly: outlineOnly)

        ctx.restoreGState()
    }

    // MARK: - 2.5D Head Features (Luminous Eyes & Whiskers)

    private static func drawMusicHeadphones(
        in ctx: CGContext,
        center: CGPoint,
        physics: CatPhysics,
        eyeTheme: EyeColorTheme,
        skin: SkinSpec
    ) {
        let t = max(0, min(1, physics.musicIntensity))
        let pop = t * t * (3.0 - 2.0 * t)
        if pop < 0.01 { return }

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y + (1.0 - pop) * -14.0)
        ctx.rotate(by: physics.headTilt.value)
        let hs = skin.shape.headScale
        if hs != 1 { ctx.scaleBy(x: hs, y: hs) }
        ctx.setAlpha(pop)

        let cf = skin.shape.cheekFullness
        let yawShift = physics.headYaw.value * 2.5
        let earX = 43.0 * cf
        let earY: CGFloat = 2.0
        let crownY: CGFloat = -36.5
        let beatPulse: CGFloat = 0.72 + 0.28 * abs(sin(physics.musicPhase))
        let accent = eyeTheme.primaryColor.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.79, green: 0.95, blue: 0.25, alpha: 1.0)
        let ar = accent.redComponent, ag = accent.greenComponent, ab = accent.blueComponent

        // 1. Over-head arch band
        let band = CGMutablePath()
        band.move(to: CGPoint(x: -earX + yawShift * 0.4, y: earY - 4.0))
        band.addCurve(to: CGPoint(x: earX + yawShift * 0.4, y: earY - 4.0),
                      control1: CGPoint(x: -earX * 0.94 + yawShift * 0.2, y: crownY - 7.5),
                      control2: CGPoint(x: earX * 0.94 + yawShift * 0.2, y: crownY - 7.5))
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor(srgbRed: 0.16, green: 0.17, blue: 0.21, alpha: 0.98).cgColor)
        ctx.setLineWidth(6.2)
        ctx.addPath(band)
        ctx.strokePath()

        // Specular highlight along top of headband
        ctx.setStrokeColor(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22).cgColor)
        ctx.setLineWidth(1.6)
        ctx.addPath(band)
        ctx.strokePath()

        // 2. Left & right cushioned over-ear cups
        for side in [-1.0, 1.0] as [CGFloat] {
            let cx = side * earX + yawShift * 0.55
            let cy = earY
            let tilt = side * -0.10
            ctx.saveGState()
            ctx.translateBy(x: cx, y: cy)
            ctx.rotate(by: tilt)

            // Soft inner ear cushion
            ctx.setFillColor(NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 0.96).cgColor)
            ctx.fillEllipse(in: CGRect(x: -side * 1.5 - 5.2, y: -12.0, width: 10.4, height: 24.0))

            // Outer matte shell
            ctx.setFillColor(NSColor(srgbRed: 0.21, green: 0.23, blue: 0.28, alpha: 0.99).cgColor)
            ctx.fillEllipse(in: CGRect(x: side * 2.0 - 6.6, y: -13.2, width: 13.2, height: 26.4))

            // Glowing accent ring pulsing gently with the beat
            ctx.setStrokeColor(NSColor(srgbRed: ar, green: ag, blue: ab, alpha: 0.88 * beatPulse).cgColor)
            ctx.setLineWidth(1.7)
            ctx.strokeEllipse(in: CGRect(x: side * 2.4 - 4.0, y: -8.2, width: 8.0, height: 16.4))
            ctx.restoreGState()
        }

        // 3. Floating vector musical notes drifting upward from the earcups
        let noteConfigs: [(side: CGFloat, phaseOff: CGFloat, doubleNote: Bool)] = [
            (-1.0, 0.00, false),
            ( 1.0, 0.36, true),
            (-1.0, 0.68, true)
        ]
        for nc in noteConfigs {
            let raw = (physics.musicPhase * 0.14 + nc.phaseOff).truncatingRemainder(dividingBy: 1.0)
            let cyc = raw < 0 ? raw + 1.0 : raw
            let fadeIn = min(1.0, cyc / 0.18)
            let fadeOut = min(1.0, (1.0 - cyc) / 0.26)
            let alpha = fadeIn * fadeOut * 0.92
            if alpha < 0.03 { continue }
            let nx = nc.side * (earX + 10.0) + sin(cyc * 6.2832 + nc.phaseOff * 4.0) * 5.5
            let ny = earY - 12.0 - cyc * 44.0
            let nScale: CGFloat = 0.78 + 0.28 * sin(cyc * 3.1416)

            ctx.saveGState()
            ctx.translateBy(x: nx, y: ny)
            ctx.scaleBy(x: nScale, y: nScale)
            let noteCol = NSColor(srgbRed: ar, green: ag, blue: ab, alpha: alpha).cgColor
            let shadowCol = NSColor(srgbRed: 0.10, green: 0.11, blue: 0.15, alpha: alpha * 0.65).cgColor
            for pass in 0..<2 {
                ctx.saveGState()
                if pass == 0 { ctx.translateBy(x: 0.8, y: 1.0) }
                let col = pass == 0 ? shadowCol : noteCol
                ctx.setFillColor(col)
                ctx.setStrokeColor(col)
                ctx.setLineWidth(1.6)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                // First notehead + stem
                ctx.fillEllipse(in: CGRect(x: -3.2, y: -2.2, width: 5.2, height: 3.8))
                ctx.move(to: CGPoint(x: 1.6, y: -0.6))
                ctx.addLine(to: CGPoint(x: 1.6, y: -11.5))
                if nc.doubleNote {
                    ctx.addLine(to: CGPoint(x: 8.4, y: -13.2))
                    ctx.addLine(to: CGPoint(x: 8.4, y: -2.4))
                    ctx.strokePath()
                    ctx.fillEllipse(in: CGRect(x: 3.6, y: -4.0, width: 5.2, height: 3.8))
                } else {
                    ctx.addQuadCurve(to: CGPoint(x: 6.2, y: -7.5), control: CGPoint(x: 5.8, y: -10.8))
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }

        ctx.restoreGState()
    }

    private static func drawHeadFeatures(
        in ctx: CGContext,
        center: CGPoint,
        physics: CatPhysics,
        eyeTheme: EyeColorTheme,
        skin: SkinSpec,
        scruffStartle: CGFloat = 0,
        scruffWide: CGFloat = 0,
        overrideSkinIris: Bool = false
    ) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: physics.headTilt.value)
        if skin.shape.headScale != 1 { ctx.scaleBy(x: skin.shape.headScale, y: skin.shape.headScale) }

        let yaw = physics.headYaw.value      // -1 (left) .. +1 (right)
        let pitch = physics.headPitch.value  // -1 (up)   .. +1 (down)
        let yawRad = yaw * KuroRig.yawPerUnit              // ~±28.5° authentic head turn
        let pitchRad = pitch * KuroRig.pitchPerUnit          // ~±20.5° authentic head nod


        // 1. 3D-Projected Eyes with authentic spherical foreshortening & parallax!
        drawEye3D(in: ctx, isLeft: true, yawRad: yawRad, pitchRad: pitchRad, physics: physics, eyeTheme: eyeTheme, skin: skin, scruffStartle: scruffStartle, scruffWide: scruffWide, overrideSkinIris: overrideSkinIris)
        drawEye3D(in: ctx, isLeft: false, yawRad: yawRad, pitchRad: pitchRad, physics: physics, eyeTheme: eyeTheme, skin: skin, scruffStartle: scruffStartle, scruffWide: scruffWide, overrideSkinIris: overrideSkinIris)

        // 1b. Optional little kitty nose + delicate `:3` mouth hint (小豆泥 charm on the Siamese!)
        if skin.palette.nose != nil || skin.palette.mouth != nil {
            ctx.saveGState()
            if let noseColor = skin.palette.nose {
                let nose = projectHead3D(x: 0, y: 8.2, z: 29.0, yawRad: yawRad, pitchRad: pitchRad).pt
                // Tiny warm dark-rose-espresso triangle nose
                let nPath = CGMutablePath()
                nPath.move(to: CGPoint(x: nose.x - 2.3, y: nose.y - 1.1))
                nPath.addQuadCurve(to: CGPoint(x: nose.x + 2.3, y: nose.y - 1.1), control: CGPoint(x: nose.x, y: nose.y - 1.6))
                nPath.addQuadCurve(to: CGPoint(x: nose.x, y: nose.y + 1.5), control: CGPoint(x: nose.x + 1.8, y: nose.y + 0.6))
                nPath.addQuadCurve(to: CGPoint(x: nose.x - 2.3, y: nose.y - 1.1), control: CGPoint(x: nose.x - 1.8, y: nose.y + 0.6))
                nPath.closeSubpath()
                ctx.setFillColor(sc(noseColor, skin).cgColor)
                ctx.addPath(nPath)
                ctx.fillPath()
            }
            if let mouthColor = skin.palette.mouth, mouthColor.a >= 0.01, physics.yawnAmount < 0.15 {
                let mouthL = projectHead3D(x: -4.2, y: 12.2, z: 28.4, yawRad: yawRad, pitchRad: pitchRad).pt
                let mouthM = projectHead3D(x: 0, y: 11.2, z: 28.8, yawRad: yawRad, pitchRad: pitchRad).pt
                let mouthR = projectHead3D(x: 4.2, y: 12.2, z: 28.4, yawRad: yawRad, pitchRad: pitchRad).pt
                // Delicate light-mocha `ω` kitty mouth (hidden while mouth is open yawning)
                ctx.setStrokeColor(sc(mouthColor, skin).cgColor)
                ctx.setLineWidth(1.05)
                ctx.setLineCap(.round)
                ctx.move(to: mouthL)
                ctx.addQuadCurve(to: mouthM, control: CGPoint(x: (mouthL.x + mouthM.x) * 0.5, y: mouthL.y + 1.6))
                ctx.addQuadCurve(to: mouthR, control: CGPoint(x: (mouthM.x + mouthR.x) * 0.5, y: mouthR.y + 1.6))
                ctx.strokePath()
            }
            ctx.restoreGState()
        }

        if usesPatternedMuzzle(skin) { drawPatternedMuzzle(in: ctx, yawRad: yawRad, pitchRad: pitchRad) }
        if physics.yawnAmount > 0.03 {
            drawYawnMouth(in: ctx, yawRad: yawRad, pitchRad: pitchRad, yawn: physics.yawnAmount, skin: skin)
        }

        // 2. 3D-Projected Whiskers (outer-side whiskers poke out past silhouette when turning!)
        drawWhiskers3D(in: ctx, yawRad: yawRad, pitchRad: pitchRad, physics: physics, skin: skin)

        // 3. Expressive emotion badges: Anger vein (💢) & Dizzy orbiting stars (✦) & Scruff pinch!
        let anger = max(0, min(1, physics.angerIntensity.value))
        if anger > 0.25 {
            let aAlpha = min(1.0, (anger - 0.25) / 0.35)
            let pulse = 1.0 + sin(physics.time * 14.0) * 0.10
            let pt = projectHead3D(x: 28.0, y: -22.0, z: 24.0, yawRad: yawRad, pitchRad: pitchRad).pt
            ctx.saveGState()
            ctx.translateBy(x: pt.x, y: pt.y)
            ctx.scaleBy(x: pulse, y: pulse)
            ctx.setStrokeColor(NSColor(calibratedRed: 0.96, green: 0.22, blue: 0.28, alpha: 0.95 * aAlpha).cgColor)
            ctx.setLineWidth(2.0)
            ctx.setLineCap(.round)
            // Classic 4-corner anime anger vein mark
            let d: CGFloat = 2.4, r: CGFloat = 6.2
            for (sx, sy): (CGFloat, CGFloat) in [(-1,-1), (1,-1), (-1,1), (1,1)] {
                ctx.move(to: CGPoint(x: sx * r, y: sy * d))
                ctx.addQuadCurve(to: CGPoint(x: sx * d, y: sy * r), control: CGPoint(x: sx * d, y: sy * d))
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        ctx.restoreGState()
    }

    private static func drawYawnMouth(in ctx: CGContext, yawRad: CGFloat, pitchRad: CGFloat, yawn: CGFloat, skin: SkinSpec) {
        let y = max(0, min(1, yawn))
        let center = projectHead3D(x: 0, y: 16.2 + y * 2.2, z: 30.2, yawRad: yawRad, pitchRad: pitchRad).pt
        let rx = 3.0 + y * 6.2
        let ry = 1.6 + y * 8.2

        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)

        // Wide upper lip, narrower rounded lower jaw — true inverted-triangle (▼) cute cat yawn
        let mouth = CGMutablePath()
        mouth.move(to: CGPoint(x: 0, y: -ry * 0.86))
        mouth.addCurve(to: CGPoint(x: rx * 0.96, y: -ry * 0.18), control1: CGPoint(x: rx * 0.62, y: -ry * 0.88), control2: CGPoint(x: rx * 1.06, y: -ry * 0.64))
        mouth.addCurve(to: CGPoint(x: 0, y: ry * 1.02), control1: CGPoint(x: rx * 0.84, y: ry * 0.34), control2: CGPoint(x: rx * 0.42, y: ry * 0.96))
        mouth.addCurve(to: CGPoint(x: -rx * 0.96, y: -ry * 0.18), control1: CGPoint(x: -rx * 0.42, y: ry * 0.96), control2: CGPoint(x: -rx * 0.84, y: ry * 0.34))
        mouth.addCurve(to: CGPoint(x: 0, y: -ry * 0.86), control1: CGPoint(x: -rx * 1.06, y: -ry * 0.64), control2: CGPoint(x: -rx * 0.62, y: -ry * 0.88))
        mouth.closeSubpath()

        ctx.setFillColor(NSColor(calibratedRed: 0.76, green: 0.18, blue: 0.24, alpha: 0.98).cgColor)
        ctx.addPath(mouth)
        ctx.fillPath()

        ctx.saveGState()
        ctx.addPath(mouth)
        ctx.clip()

        // Inner upper-palate cavity shadow
        ctx.setFillColor(NSColor(calibratedRed: 0.48, green: 0.08, blue: 0.14, alpha: 0.60).cgColor)
        ctx.fillEllipse(in: CGRect(x: -rx * 0.54, y: -ry * 0.80, width: rx * 1.08, height: ry * 0.94))
        ctx.setFillColor(NSColor(calibratedRed: 0.36, green: 0.05, blue: 0.10, alpha: 0.40).cgColor)
        ctx.fillEllipse(in: CGRect(x: -rx * 0.34, y: -ry * 0.52, width: rx * 0.68, height: ry * 0.56))

        // Cute pink tongue curling gently upward/forward from the wider lower jaw
        if y > 0.18 {
            let tAlpha = min(1.0, (y - 0.18) / 0.32)
            ctx.setFillColor(NSColor(calibratedRed: 0.96, green: 0.48, blue: 0.56, alpha: 0.95 * tAlpha).cgColor)
            let tongue = CGMutablePath()
            tongue.move(to: CGPoint(x: -rx * 0.72, y: ry * 0.62))
            tongue.addCurve(to: CGPoint(x: 0, y: ry * 0.22), control1: CGPoint(x: -rx * 0.66, y: ry * 0.14), control2: CGPoint(x: -rx * 0.26, y: ry * 0.06))
            tongue.addCurve(to: CGPoint(x: rx * 0.72, y: ry * 0.62), control1: CGPoint(x: rx * 0.26, y: ry * 0.06), control2: CGPoint(x: rx * 0.66, y: ry * 0.14))
            tongue.addQuadCurve(to: CGPoint(x: -rx * 0.72, y: ry * 0.62), control: CGPoint(x: 0, y: ry * 1.24))
            tongue.closeSubpath()
            ctx.addPath(tongue)
            ctx.fillPath()

            ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.78, alpha: 0.48 * tAlpha).cgColor)
            ctx.fillEllipse(in: CGRect(x: -rx * 0.34, y: ry * 0.16, width: rx * 0.68, height: ry * 0.24))

            ctx.setStrokeColor(NSColor(calibratedRed: 0.78, green: 0.25, blue: 0.34, alpha: 0.50 * tAlpha).cgColor)
            ctx.setLineWidth(0.85)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: 0, y: ry * 0.22))
            ctx.addLine(to: CGPoint(x: 0, y: ry * 0.50))
            ctx.strokePath()

            ctx.setStrokeColor(NSColor(calibratedRed: 0.72, green: 0.20, blue: 0.29, alpha: 0.45 * tAlpha).cgColor)
            ctx.setLineWidth(0.95)
            ctx.move(to: CGPoint(x: -rx * 0.42, y: ry * 0.56))
            ctx.addQuadCurve(to: CGPoint(x: rx * 0.42, y: ry * 0.56), control: CGPoint(x: 0, y: ry * 0.42))
            ctx.strokePath()
        }

        if y > 0.28 {
            let fScale = min(1.0, (y - 0.28) / 0.32)
            ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.99, blue: 0.96, alpha: 0.98).cgColor)
            let upperBaseY = -ry * 0.68
            let upperLen = (2.1 + y * 1.9) * fScale
            let upperHalfW = (0.95 + y * 0.42) * fScale
            for sign: CGFloat in [-1, 1] {
                let fx = sign * rx * 0.26
                let fang = CGMutablePath()
                fang.move(to: CGPoint(x: fx - upperHalfW, y: upperBaseY - 0.8))
                fang.addLine(to: CGPoint(x: fx + upperHalfW, y: upperBaseY - 0.8))
                fang.addQuadCurve(to: CGPoint(x: fx - sign * 0.18, y: upperBaseY + upperLen), control: CGPoint(x: fx + upperHalfW * 0.45, y: upperBaseY + upperLen * 0.62))
                fang.addQuadCurve(to: CGPoint(x: fx - upperHalfW, y: upperBaseY - 0.8), control: CGPoint(x: fx - upperHalfW * 0.45, y: upperBaseY + upperLen * 0.62))
                fang.closeSubpath()
                ctx.addPath(fang)
                ctx.fillPath()
            }
            let lowerBaseY = ry * 0.84
            let lowerLen = (1.4 + y * 1.2) * fScale
            let lowerHalfW = (0.78 + y * 0.30) * fScale
            for sign: CGFloat in [-1, 1] {
                let fx = sign * rx * 0.42
                let fang = CGMutablePath()
                fang.move(to: CGPoint(x: fx - lowerHalfW, y: lowerBaseY + 0.8))
                fang.addLine(to: CGPoint(x: fx + lowerHalfW, y: lowerBaseY + 0.8))
                fang.addQuadCurve(to: CGPoint(x: fx - sign * 0.12, y: lowerBaseY - lowerLen), control: CGPoint(x: fx + lowerHalfW * 0.4, y: lowerBaseY - lowerLen * 0.55))
                fang.addQuadCurve(to: CGPoint(x: fx - lowerHalfW, y: lowerBaseY + 0.8), control: CGPoint(x: fx - lowerHalfW * 0.4, y: lowerBaseY - lowerLen * 0.55))
                fang.closeSubpath()
                ctx.addPath(fang)
                ctx.fillPath()
            }
        }
        ctx.restoreGState()

        let rimColor: NSColor = (skin.palette.body.luminance < 0.25 || skin.colorpoint)
            ? NSColor(calibratedRed: 0.42, green: 0.08, blue: 0.12, alpha: 0.85)
            : NSColor(calibratedRed: 0.56, green: 0.22, blue: 0.26, alpha: 0.72)
        ctx.setStrokeColor(rimColor.cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(mouth)
        ctx.strokePath()

        ctx.restoreGState()
    }

    // Small opaque nose and soft mouth on the existing white muzzle, below whiskers.
    // All control points share the head's yaw/pitch projection; the caller applies roll.
    private static func drawPatternedMuzzle(in ctx: CGContext, yawRad: CGFloat, pitchRad: CGFloat) {
        let local: [CGPoint] = [CGPoint(x: -2.9, y: 8.5), CGPoint(x: -1.8, y: 8.1), CGPoint(x: 1.8, y: 8.1), CGPoint(x: 2.9, y: 8.5), CGPoint(x: 3.2, y: 8.9), CGPoint(x: 0.8, y: 12.1), CGPoint(x: 0, y: 12.3), CGPoint(x: -0.8, y: 12.1), CGPoint(x: -3.2, y: 8.9), CGPoint(x: -2.9, y: 8.5), CGPoint(x: -5.9, y: 14.4), CGPoint(x: -4.7, y: 18), CGPoint(x: -1.4, y: 18), CGPoint(x: 0, y: 14.3), CGPoint(x: 1.4, y: 18), CGPoint(x: 4.7, y: 18), CGPoint(x: 5.9, y: 14.4), CGPoint(x: 0, y: 12.0)]
        let p = local.map { projectHead3D(x: $0.x, y: $0.y, z: 30, yawRad: yawRad, pitchRad: pitchRad).pt }
        ctx.saveGState()
        let nose = CGMutablePath()
        nose.move(to: p[0])
        nose.addCurve(to: p[3], control1: p[1], control2: p[2])
        nose.addCurve(to: p[6], control1: p[4], control2: p[5])
        nose.addCurve(to: p[9], control1: p[7], control2: p[8])
        nose.closeSubpath()
        ctx.setFillColor(rgb(0xD98F9B).cgColor)
        ctx.addPath(nose); ctx.fillPath()
        ctx.setStrokeColor(rgb(0x8B8C86, 0.78).cgColor)
        ctx.setLineWidth(1.15); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.move(to: p[17]); ctx.addLine(to: p[13])
        ctx.move(to: p[10]); ctx.addCurve(to: p[13], control1: p[11], control2: p[12])
        ctx.addCurve(to: p[16], control1: p[14], control2: p[15]); ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawEar3D(
        in ctx: CGContext,
        isLeft: Bool,
        yawRad: CGFloat,
        pitchRad: CGFloat,
        fold: CGFloat,
        twitch: CGFloat,
        skin: SkinSpec,
        outlineOnly: Bool = false
    ) {
        let bd = build(skin)
        let sign: CGFloat = isLeft ? -1.0 : 1.0
        let foldAngle = sign * (bd.earFold + fold * 0.34) + twitch
        let earLen: CGFloat = bd.earLen

        let tipDx = sin(foldAngle) * earLen
        let tipDy = -cos(foldAngle) * earLen

        // Bases anchored comfortably inside the upper skull contour so they merge seamlessly at every yaw/pitch!
        let earShiftX = (bd.earInX + bd.earOutX) * 0.5 * (skin.shape.earSpacing - 1.0)
        var innerBase3D = projectHead3D(x: sign * (bd.earInX + earShiftX), y: bd.earInY, z: 0.0, yawRad: yawRad, pitchRad: pitchRad).pt
        var outerBase3D = projectHead3D(x: sign * (bd.earOutX + earShiftX), y: bd.earOutY, z: -2.0, yawRad: yawRad, pitchRad: pitchRad).pt
        var tip3D       = projectHead3D(x: sign * (bd.earTipX + earShiftX) + tipDx, y: bd.earTipY + tipDy, z: -3.0, yawRad: yawRad, pitchRad: pitchRad).pt
        let es = skin.shape.earSize
        if es != 1 { // grow / shrink around the middle of the ear base
            let m = CGPoint(x: (innerBase3D.x + outerBase3D.x) * 0.5, y: (innerBase3D.y + outerBase3D.y) * 0.5)
            innerBase3D = CGPoint(x: around(innerBase3D.x, m.x, es), y: around(innerBase3D.y, m.y, es))
            outerBase3D = CGPoint(x: around(outerBase3D.x, m.x, es), y: around(outerBase3D.y, m.y, es))
            tip3D = CGPoint(x: around(tip3D.x, m.x, es), y: around(tip3D.y, m.y, es))
        }
        let ebw = skin.shape.earBaseWidth
        if ebw != 1 {
            let m = CGPoint(x: (innerBase3D.x + outerBase3D.x) * 0.5, y: (innerBase3D.y + outerBase3D.y) * 0.5)
            innerBase3D = CGPoint(x: around(innerBase3D.x, m.x, ebw), y: around(innerBase3D.y, m.y, ebw))
            outerBase3D = CGPoint(x: around(outerBase3D.x, m.x, ebw), y: around(outerBase3D.y, m.y, ebw))
        }

        // Soft plush rounded-tip feline ear
        let ep = skin.shape.earPointiness
        let tipSpread: CGFloat = bd.earTipSpread / ep
        let tipLeft  = CGPoint(x: tip3D.x - sign * tipSpread, y: tip3D.y + 2.8)
        let tipRight = CGPoint(x: tip3D.x + sign * tipSpread, y: tip3D.y + 3.2)

        let ear = CGMutablePath()
        ear.move(to: innerBase3D)
        ear.addQuadCurve(
            to: tipLeft,
            control: CGPoint(x: (innerBase3D.x + tipLeft.x) * 0.5 - sign * 1.5, y: (innerBase3D.y + tipLeft.y) * 0.5 - 2.0)
        )
        ear.addQuadCurve(to: tipRight, control: CGPoint(x: tip3D.x, y: tip3D.y - 2.2 * ep))
        ear.addQuadCurve(
            to: outerBase3D,
            control: CGPoint(x: (outerBase3D.x + tipRight.x) * 0.5 + sign * 2.5, y: (outerBase3D.y + tipRight.y) * 0.5 - 2.0)
        )
        ear.closeSubpath()

        ctx.saveGState()
        if outlineOnly {
            ctx.setStrokeColor(blackOutlineColor.cgColor)
            ctx.setLineWidth(blackOutlineWidth * 2.0)
            ctx.setLineJoin(.round)
            ctx.setLineCap(.round)
            ctx.addPath(ear)
            ctx.strokePath()
            ctx.restoreGState()
            return
        }
        let space: SkinSpace = isLeft ? .leftEar : .rightEar
        if let earGrad = skin.partGradients[space.rawValue] {
            let earMid = CGPoint(x: (innerBase3D.x + outerBase3D.x) * 0.5, y: (innerBase3D.y + outerBase3D.y) * 0.5)
            ctx.saveGState()
            ctx.addPath(ear)
            let srgb = usesSRGB(skin)
            ctx.clip()
            drawClampedPartGradient(in: ctx, earGrad, start: earMid, end: tip3D, srgb: srgb)
            ctx.restoreGState()
        } else {
            ctx.setFillColor(sc(skin.palette.earOuter, skin).cgColor)
            ctx.addPath(ear)
            ctx.fillPath()
        }

        // Optional inner ear hollow (warm dusty cocoa on the Siamese)
        if let innerColor = skin.palette.earInner {
            let inI = CGPoint(x: innerBase3D.x + (tip3D.x - innerBase3D.x) * 0.24 + sign * 3.0,
                              y: innerBase3D.y + (tip3D.y - innerBase3D.y) * 0.16)
            let outI = CGPoint(x: outerBase3D.x + (tip3D.x - outerBase3D.x) * 0.20 - sign * 3.8,
                               y: outerBase3D.y + (tip3D.y - outerBase3D.y) * 0.18)
            let tipI = CGPoint(x: (innerBase3D.x + outerBase3D.x) * 0.16 + tip3D.x * 0.68,
                               y: (innerBase3D.y + outerBase3D.y) * 0.14 + tip3D.y * 0.72 + 2.5)
            let inner = CGMutablePath()
            inner.move(to: inI)
            inner.addQuadCurve(to: tipI, control: CGPoint(x: (inI.x + tipI.x) * 0.5 - sign * 0.8, y: (inI.y + tipI.y) * 0.5))
            inner.addQuadCurve(to: outI, control: CGPoint(x: (outI.x + tipI.x) * 0.5 + sign * 1.2, y: (outI.y + tipI.y) * 0.5))
            inner.closeSubpath()
            ctx.setFillColor(sc(innerColor, skin).cgColor)
            ctx.addPath(inner)
            ctx.fillPath()
        }

        if skin.hasPartArt(space) {
            let srgb = usesSRGB(skin)
            // Ear space: (-50,0) inner base, (50,0) outer base, (0,-100) tip; mirrored per ear.
            let m = CGPoint(x: (innerBase3D.x + outerBase3D.x) * 0.5, y: (innerBase3D.y + outerBase3D.y) * 0.5)
            let inB = innerBase3D, outB = outerBase3D, tipP = tip3D
            let map: (CGPoint) -> CGPoint = { p in
                let u = p.x / 100, v = -p.y / 100
                return CGPoint(x: m.x + u * (outB.x - inB.x) + v * (tipP.x - m.x), y: m.y + u * (outB.y - inB.y) + v * (tipP.y - m.y))
            }
            ctx.saveGState()
            ctx.addPath(ear)
            ctx.clip()
            for region in skin.regions where region.space == space { drawRegion(in: ctx, region, srgb: srgb, map: map) }
            for mark in skin.marks where mark.space == space { drawMark(in: ctx, mark, srgb: srgb, map: map) }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    private static func drawEye3D(
        in ctx: CGContext,
        isLeft: Bool,
        yawRad: CGFloat,
        pitchRad: CGFloat,
        physics: CatPhysics,
        eyeTheme: EyeColorTheme,
        skin: SkinSpec,
        scruffStartle: CGFloat = 0,
        scruffWide: CGFloat = 0,
        overrideSkinIris: Bool = false
    ) {
        let sign: CGFloat = isLeft ? -1.0 : 1.0
        let customIris = overrideSkinIris ? nil : ((isLeft ? skin.palette.irisLeft : skin.palette.irisRight) ?? skin.palette.iris)
        let customPupil = (isLeft ? skin.palette.pupilLeft : skin.palette.pupilRight) ?? skin.palette.pupil
        let eyeColor = customIris.map { sc($0, skin) } ?? eyeTheme.primaryColor
        let siameseBlue = customIris == nil && eyeTheme == .siameseBlue

        // Eye sits on the front surface of the 3D head sphere at (±17.5, -2.0, +28.0)
        let proj = projectHead3D(x: sign * 17.2, y: -2.0, z: 27.5, yawRad: yawRad, pitchRad: pitchRad)

        // Authentic spherical foreshortening: the eye turning away toward the edge narrows horizontally!
        let eyeNormalAngle = yawRad + sign * 0.34
        let foreshortenX = max(0.64, min(1.06, cos(eyeNormalAngle) / cos(0.34)))
        let foreshortenY = max(0.78, min(1.03, cos(pitchRad * 0.85)))

        ctx.saveGState()
        ctx.translateBy(x: proj.pt.x, y: proj.pt.y)
        ctx.scaleBy(x: foreshortenX, y: foreshortenY)

        // Mode 0: Dizzy spinning spiral eyes (@ @) — appear AFTER initial golden stars warning (>0.28)!
        let dizzy = max(0, min(1, max(physics.dizzyIntensity.value, physics.scruffDizzyIntensity.value)))
        if dizzy > 0.28 {
            ctx.setFillColor(NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.96, alpha: 0.95).cgColor)
            ctx.fillEllipse(in: CGRect(x: -11.5, y: -11.0, width: 23.0, height: 22.0))
            ctx.setStrokeColor(NSColor(calibratedRed: 0.14, green: 0.14, blue: 0.18, alpha: 0.95).cgColor)
            ctx.setLineWidth(1.85)
            ctx.setLineCap(.round)
            let spiral = CGMutablePath()
            let spin = physics.dizzyPhase * (isLeft ? 1.0 : -1.0)
            for step in 0...42 {
                let t = CGFloat(step) / 42.0
                let theta = spin + t * .pi * 5.2
                let rad = 1.0 + t * 8.6
                let px = cos(theta) * rad
                let py = sin(theta) * rad
                if step == 0 { spiral.move(to: CGPoint(x: px, y: py)) }
                else { spiral.addLine(to: CGPoint(x: px, y: py)) }
            }
            ctx.addPath(spiral)
            ctx.strokePath()
            ctx.restoreGState()
            return
        }

        let headCol = skin.palette.headBody ?? skin.palette.body
        let bodyLuma = 0.299 * headCol.r + 0.587 * headCol.g + 0.114 * headCol.b
        let pointsLuma: CGFloat = skin.palette.points.map { 0.299 * $0.r + 0.587 * $0.g + 0.114 * $0.b } ?? 1.0
        let isDarkEyeArea = bodyLuma < 0.28 || (skin.colorpoint && pointsLuma < 0.38)
        // Keep the closed-lid curves, but match the selected/custom iris in every state.
        let closedLidColor = eyeColor.cgColor

        // Mode 1: Happy closed curved line eyes (petting head!)
        if physics.isHappyClosedEyes {
            ctx.setStrokeColor(closedLidColor)
            ctx.setLineWidth(2.6)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: -11.5, y: 1.0))
            ctx.addQuadCurve(
                to: CGPoint(x: 11.5, y: 1.0),
                control: CGPoint(x: sign * 1.5, y: 3.4)
            )
            ctx.strokePath()
            ctx.restoreGState()
            return
        }

        // Mode 1b: Visible closed sleeping eyelids on light-faced cats, matching the current iris.
        if !isDarkEyeArea && physics.sleepiness > 0.62 && scruffStartle < 0.15 {
            ctx.setStrokeColor(closedLidColor)
            ctx.setLineWidth(2.5)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: -10.5, y: 0.4))
            ctx.addQuadCurve(
                to: CGPoint(x: 10.5, y: 0.4),
                control: CGPoint(x: 0, y: 5.2)
            )
            ctx.strokePath()
            ctx.restoreGState()
            return
        }

        // Mode 2: Blissful half-squint glowing lime slits (petting back/body!)
        if physics.isBlissfulSquint {
            ctx.setFillColor(eyeColor.cgColor)
            let slit = CGMutablePath()
            slit.move(to: CGPoint(x: -11.5, y: -0.5))
            slit.addQuadCurve(to: CGPoint(x: 11.5, y: -0.5), control: CGPoint(x: 0, y: 0.6))
            slit.addQuadCurve(to: CGPoint(x: -11.5, y: -0.5), control: CGPoint(x: 0, y: 4.8))
            slit.closeSubpath()
            ctx.addPath(slit)
            ctx.fillPath()
            if !isDarkEyeArea {
                ctx.setStrokeColor(closedLidColor)
                ctx.setLineWidth(1.6)
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: -11.2, y: -0.5))
                ctx.addQuadCurve(to: CGPoint(x: 11.2, y: -0.5), control: CGPoint(x: 0, y: 0.6))
                ctx.strokePath()
            }
            ctx.restoreGState()
            return
        }

        let hunt = max(0, min(1, max(physics.huntIntensity.value, scruffWide * 0.94)))

        // Subtle feline eye angle (straightens slightly when wide-eyed hunting!)
        ctx.rotate(by: sign * (0.06 * (1.0 - hunt * 0.6)))

        // Eyes grow rounder & slightly larger in full hunting focus!
        let isSiameseEye = build(skin).sleekEyes && siameseBlue
        let rx: CGFloat = (isSiameseEye ? 11.4 + hunt * 1.3 : 12.0 + hunt * 1.1)
        let ry: CGFloat = (isSiameseEye ? 9.8 + hunt * 2.0 : 10.8 + hunt * 1.8)
        let eyeRect = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)

        // Clip to the visible opening before painting any iris/pupil pixels.
        // Painting a lid over an antialiased oval leaves a colored fringe.
        ctx.saveGState()
        ctx.addEllipse(in: eyeRect)
        ctx.clip()

        let closure = max(0, min(1, max(physics.effectiveEyeClosure, scruffStartle * 0.44)))
        if closure >= 1 {
            ctx.restoreGState()
            ctx.restoreGState()
            return
        }
        if closure > 0 {
            ctx.clip(to: CGRect(x: -rx - 2, y: -ry + 2 * ry * closure,
                                width: 2 * rx + 4, height: 2 * ry * (1 - closure)))
        }
        // Angry furrowed V-brow slant clipped cleanly inside the eye so every skin's real forehead fur (including Siamese mask!) shows through seamlessly!
        let anger = max(0, min(1, physics.angerIntensity.value))
        if anger > 0.15 {
            let angryCut = CGMutablePath()
            let drop = 7.5 * anger
            angryCut.move(to: CGPoint(x: sign * (rx + 4), y: -ry + 1.5))
            angryCut.addLine(to: CGPoint(x: -sign * (rx + 4), y: -ry + 2.5 + drop))
            angryCut.addLine(to: CGPoint(x: -sign * (rx + 4), y: ry + 4))
            angryCut.addLine(to: CGPoint(x: sign * (rx + 4), y: ry + 4))
            angryCut.closeSubpath()
            ctx.addPath(angryCut)
            ctx.clip()
        }

        // Luminous iris (flat-art translucent pale crystal ice-blue top-to-bottom wash for Siamese!)
        ctx.setFillColor(eyeColor.cgColor)
        ctx.fill(eyeRect)
        if siameseBlue, let irisGrad = siameseIrisGradient {
            ctx.drawLinearGradient(
                irisGrad,
                start: CGPoint(x: 0, y: -ry),
                end: CGPoint(x: 0, y: ry),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Pupil morphs smoothly from vertical almond slit -> HUGE round black boba pupil when hunting!
        let gaze = physics.eyeGaze.point
        let px = gaze.x * (4.2 - hunt * 1.2)
        let py = gaze.y * (3.6 - hunt * 1.0)
        let pScale = physics.pupilScale.value
        let normalW: CGFloat = 5.0 * pScale
        let normalH: CGFloat = 13.5 * min(1.12, pScale)
        let huntDiameter: CGFloat = 18.8 // huge round boba pupil leaving an electric chartreuse ring!
        let pupilW = normalW + (huntDiameter - normalW) * hunt
        let pupilH = normalH + (huntDiameter - normalH) * hunt
        let pupilRect = CGRect(x: px - pupilW * 0.5, y: py - pupilH * 0.5, width: pupilW, height: pupilH)
        // Photo-sampled hazel: #DAB257 outside, a narrow #8D9180 ring by the pupil.
        // Paint inside the existing lid clip and follow the animated pupil position/size.
        if customIris == nil && eyeTheme == .referenceHazel {
            for i in 0...24 {
                ctx.setFillColor(hazelRingColors[i])
                let rim = (1 - CGFloat(i) / 24) * 2.2
                ctx.fillEllipse(in: pupilRect.insetBy(dx: -rim, dy: -rim))
            }
        }
        ctx.setFillColor((customPupil.map { sc($0, skin) } ?? catBlack).cgColor)
        ctx.fillEllipse(in: pupilRect)

        // Tiny crisp white specular sparkle dot (subtle catchlight on translucent Siamese blue eyes + hunting boba sparkle!)
        if hunt > 0.25 {
            let glintAlpha = min(1.0, (hunt - 0.25) / 0.55) * 0.92
            ctx.setFillColor(NSColor(calibratedWhite: 1.0, alpha: glintAlpha).cgColor)
            let glintR: CGFloat = 2.1 + hunt * 0.9
            ctx.fillEllipse(in: CGRect(
                x: px - pupilW * 0.22 - glintR * 0.5,
                y: py - pupilH * 0.22 - glintR * 0.5,
                width: glintR * 2,
                height: glintR * 2
            ))
            // Second crisp lower specular dot when scruff-lifted aloft for extra watery pleading appeal
            if scruffWide > 0.25 {
                let sAlpha = min(1.0, (scruffWide - 0.25) / 0.45) * 0.88
                ctx.setFillColor(NSColor(calibratedWhite: 1.0, alpha: sAlpha).cgColor)
                let sr: CGFloat = 1.45
                ctx.fillEllipse(in: CGRect(x: px + pupilW * 0.16 - sr, y: py + pupilH * 0.18 - sr, width: sr * 2, height: sr * 2))
            }
        } else if siameseBlue {
            ctx.setFillColor(NSColor(calibratedWhite: 1.0, alpha: 0.86).cgColor)
            let glintR: CGFloat = 1.65
            ctx.fillEllipse(in: CGRect(
                x: px - 2.9 - glintR,
                y: py - 3.6 - glintR,
                width: glintR * 2,
                height: glintR * 2
            ))
        }

        ctx.restoreGState()
        ctx.restoreGState()
    }

    private static func drawWhiskers3D(
        in ctx: CGContext,
        yawRad: CGFloat,
        pitchRad: CGFloat,
        physics: CatPhysics,
        skin: SkinSpec
    ) {
        let wiggle = sin(physics.time * 4.5) * (max(physics.petHeadIntensity, physics.petBodyIntensity) * 1.2)
        ctx.saveGState()
        ctx.setStrokeColor(sc(skin.palette.whiskers, skin).cgColor)
        ctx.setLineWidth(1.0)
        ctx.setLineCap(.round)

        // 3D cheek whiskers — when turning left, left whiskers naturally poke past silhouette
        // while right whiskers sweep inward across the cheek (exact Xiaohongshu effect!)
        for sign in [-1.0, 1.0] as [CGFloat] {
            let rows: [(CGFloat, CGFloat, CGFloat)] = [
                (10.5, 36.5, 8.8 + wiggle),
                (14.2, 37.8, 14.2 + wiggle * 0.5),
                (18.0, 35.5, 19.6 - wiggle * 0.4)
            ]
            for (y0, xEnd, yEnd) in rows {
                let p0 = projectHead3D(x: sign * 24.0, y: y0, z: 23.0, yawRad: yawRad, pitchRad: pitchRad).pt
                let p2 = projectHead3D(x: sign * xEnd, y: yEnd, z: 14.0, yawRad: yawRad, pitchRad: pitchRad).pt
                let ctrl = CGPoint(x: (p0.x + p2.x) * 0.5, y: (p0.y + p2.y) * 0.5 - 0.8)
                ctx.move(to: p0)
                ctx.addQuadCurve(to: p2, control: ctrl)
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    // MARK: - Front Paws (Idle Sitting & Dynamic Reaching with Signature Outlines / Colour-point Socks)

    private static func drawFrontPaws(
        in ctx: CGContext,
        seatX: CGFloat,
        seatY: CGFloat,
        breath: CGFloat,
        physics: CatPhysics,
        skin: SkinSpec,
        outlineOnly: Bool = false
    ) {
        // tabletNib is already spring-smoothed: use the same geometric contact for pen and paw,
        // avoiding a second spring lag that would let the barrel slip out of the fingers.
        let lPos = physics.leftPaw.point
        let rPos = physics.rightPaw.point

        let lDist = hypot(lPos.x - CatPhysics.leftPawRest.x, lPos.y - CatPhysics.leftPawRest.y)
        let rDist = hypot(rPos.x - CatPhysics.rightPawRest.x, rPos.y - CatPhysics.rightPawRest.y)

        // Attach to the transformed chest, cleanly below the moving chin/cheeks so limbs never clip into face!
        let bd = build(skin)
        let bw = skin.shape.bodyWidth
        let headLift: CGFloat = bd.headLift
        let lie = max(0, min(1, physics.lieIntensity.value))
        let lieS = lie * lie * (3.0 - 2.0 * lie)
        let headBottom: CGFloat = 126 + headLift + lieS * 60.0 + physics.headOffsetY.value + physics.headPitch.value * 4.8 + breath * 1.1
        // When curling into a cozy sleeping ball, tuck front legs downward smoothly beneath the chin before fading!
        let armSp = skin.shape.armSpacing
        let armLen = skin.shape.armLength
        let armRY = skin.shape.armRootY
        let shX: CGFloat = bd.shoulderX * bw * armSp
        let approved = !skin.colorpoint && skin.palette.belly != nil && skin.palette.belly == skin.palette.legs && !skin.idleLegsTinted && !skin.marks.isEmpty
        let shoulderDepth: CGFloat = max(16.0, (approved ? 43.0 : 49.0) - armRY)
        let tiltChinDrop: CGFloat = abs(sin(physics.headTilt.value)) * 20.0 * skin.shape.cheekFullness * skin.shape.headScale + max(0, skin.shape.headScale - 1.0) * 32.0
        let faceClearance: CGFloat = (approved ? 52.0 : 51.0) + tiltChinDrop
        let faceBottom = headBottom + faceClearance
        func shoulder(_ x: CGFloat) -> CGPoint {
            let sy = physics.bodySquash.value * (1.0 - lieS * KuroRig.lieSquash)
            let sx = (1.0 + (1.0 - physics.bodySquash.value) * KuroRig.squashWiden) * (1.0 + lieS * KuroRig.lieWiden)
            let c = cos(physics.bodyTilt.value), s = sin(physics.bodyTilt.value)
            return CGPoint(x: seatX + x*sx*c + shoulderDepth*sy*s,
                           y: max(seatY + x*sx*s - shoulderDepth*sy*c, faceBottom - max(0, -armRY) * 0.6))
        }
        let leftShoulder = shoulder(-shX)
        let rightShoulder = shoulder(shX)
        // Align idle sitting forearm root with typing shoulder(±shX) when awake; keep inward/downward tuck during sleep.
        let leftIdleTop = CGPoint(x: leftShoulder.x + lieS * 5.0, y: leftShoulder.y + lieS * 16.0)
        let rightIdleTop = CGPoint(x: rightShoulder.x - lieS * 5.0, y: rightShoulder.y + lieS * 16.0)
        let idleBotX: CGFloat = bd.idleBotX * bw * armSp - lieS * 4.5
        let idleBotY: CGFloat = max(max(leftIdleTop.y, rightIdleTop.y) + 14.0, (seatY + 12.0 + (armLen - 1.0) * 16.0) + lieS * 12.0)
        let idleAlpha: CGFloat = 1.0 - smoothstep(0.48, 0.78, lieS)

        let elbowFlare = (armLen - 1.0) * 18.0
        // Left arm
        if lDist < 6.0 && !physics.leftPawOnMouse && !physics.leftPawTyping {
            if idleAlpha > 0.01 {
                ctx.saveGState()
                if !outlineOnly && idleAlpha < 0.995 { ctx.setAlpha(idleAlpha) }
                drawIdleFrontLeg(in: ctx, top: leftIdleTop, bottom: CGPoint(x: seatX - idleBotX, y: idleBotY), isLeft: true, skin: skin, outlineOnly: outlineOnly)
                ctx.restoreGState()
            }
        } else {
            let mid = CGPoint(
                x: (leftShoulder.x + lPos.x) * 0.5 - (physics.leftPawOnMouse ? 8 : 6) - elbowFlare,
                y: (leftShoulder.y + lPos.y) * 0.5 - 6 + elbowFlare * 0.4
            )
            drawLimb(
                in: ctx,
                start: leftShoulder,
                control: mid,
                end: lPos,
                startWidth: bd.limbStartW,
                endWidth: bd.limbEndW,
                outlineOnLeftSide: false,
                outlineAlpha: 0.78,
                skin: skin,
                frontPaw: true,
                outlineOnly: outlineOnly
            )
        }

        // Right arm
        if rDist < 6.0 && !physics.rightPawTyping {
            if idleAlpha > 0.01 {
                ctx.saveGState()
                if !outlineOnly && idleAlpha < 0.995 { ctx.setAlpha(idleAlpha) }
                drawIdleFrontLeg(in: ctx, top: rightIdleTop, bottom: CGPoint(x: seatX + idleBotX, y: idleBotY), isLeft: false, skin: skin, outlineOnly: outlineOnly)
                ctx.restoreGState()
            }
        } else {
            let mid = CGPoint(
                x: (rightShoulder.x + rPos.x) * 0.5 + 4 + elbowFlare,
                y: (rightShoulder.y + rPos.y) * 0.5 - 6 + elbowFlare * 0.4
            )
            drawLimb(
                in: ctx,
                start: rightShoulder,
                control: mid,
                end: rPos,
                startWidth: bd.limbStartW,
                endWidth: bd.limbEndW,
                outlineOnLeftSide: true,
                outlineAlpha: 0.78,
                skin: skin,
                frontPaw: true,
                outlineOnly: outlineOnly
            )
        }
    }

    /// Signature tucked sitting front legs (black with mint lines OR colour-point cream-to-chocolate socks!)
    private static func drawIdleFrontLeg(in ctx: CGContext, top: CGPoint, bottom: CGPoint, isLeft: Bool, skin: SkinSpec, outlineOnly: Bool = false) {
        if outlineOnly { return }
        let pal = skin.palette
        let sign: CGFloat = isLeft ? -1.0 : 1.0
        ctx.saveGState()

        if let point = pal.points {
            // Creamy upper leg dipping smoothly into adorable seal-point chocolate socks resting on the keyboard!
            let mid = pal.pointsMid ?? point
            let legRect = CGRect(x: bottom.x - 7.5, y: top.y, width: 15.0, height: bottom.y - top.y + 5.0)
            let legPath = CGPath(roundedRect: legRect, cornerWidth: 6.5, cornerHeight: 6.5, transform: nil)
            ctx.saveGState()
            ctx.addPath(legPath)
            ctx.clip()
            let cs = skinColorSpace(skin)
            let colors = [
                sc(pal.body, 0.0, skin).cgColor,
                sc(mid, 0.75, skin).cgColor,
                sc(point, skin).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.05, 0.50, 0.82]) {
                ctx.drawLinearGradient(
                    grad,
                    start: CGPoint(x: top.x, y: top.y),
                    end: CGPoint(x: bottom.x, y: bottom.y + 5.0),
                    options: []
                )
            }
            ctx.restoreGState()
        } else {
            let srgb = usesSRGB(skin)
            let cs = skinColorSpace(skin)
            // Smooth shoulder-fade leg fill so palette.legs shows cleanly on idle sitting legs too
            // ("idleLegs": "legs"; the built-in coats use "chest" and keep their approved look)
            let legShape = CGMutablePath()
            legShape.move(to: CGPoint(x: top.x + sign * 8.5, y: top.y))
            legShape.addQuadCurve(
                to: CGPoint(x: bottom.x + sign * 7.5, y: bottom.y - 1),
                control: CGPoint(x: top.x + sign * 9.5, y: (top.y + bottom.y) * 0.5)
            )
            legShape.addQuadCurve(
                to: CGPoint(x: bottom.x + sign * 0.8, y: bottom.y + 5.2),
                control: CGPoint(x: bottom.x + sign * 7.0, y: bottom.y + 5.2)
            )
            legShape.addQuadCurve(
                to: CGPoint(x: bottom.x - sign * 6.0, y: bottom.y - 1),
                control: CGPoint(x: bottom.x - sign * 6.2, y: bottom.y + 5.2)
            )
            legShape.addQuadCurve(
                to: CGPoint(x: top.x - sign * 7.0, y: top.y + 4),
                control: CGPoint(x: top.x - sign * 6.5, y: (top.y + bottom.y) * 0.5)
            )
            legShape.closeSubpath()
            let armSpace: SkinSpace = isLeft ? .leftArm : .rightArm
            if let armGrad = skin.partGradients[armSpace.rawValue] {
                ctx.saveGState()
                ctx.addPath(legShape)
                ctx.clip()
                drawClampedPartGradient(in: ctx, armGrad, start: top, end: CGPoint(x: bottom.x, y: bottom.y + 5.0), srgb: srgb)
                ctx.restoreGState()
            } else if skin.idleLegsTinted {
                ctx.saveGState()
                ctx.addPath(legShape)
                ctx.clip()
                let legCols = [sc(pal.legs, 0.0, skin).cgColor, sc(pal.legs, skin).cgColor, sc(pal.legs, skin).cgColor] as CFArray
                if let legGrad = CGGradient(colorsSpace: cs, colors: legCols, locations: [0.04, 0.32, 1.0]) {
                    ctx.drawLinearGradient(
                        legGrad,
                        start: CGPoint(x: top.x, y: top.y),
                        end: CGPoint(x: bottom.x, y: bottom.y + 5.0),
                        options: [.drawsAfterEndLocation]
                    )
                }
                ctx.restoreGState()
            }

            if skin.hasPartArt(armSpace) {
                let map: (CGPoint) -> CGPoint = { p in
                    let t = max(0, min(1, p.x / 100.0))
                    let cx = top.x + (bottom.x - top.x) * t
                    let cy = top.y + (bottom.y - top.y) * t
                    let hw: CGFloat = 8.0 - 1.2 * t
                    return CGPoint(x: cx + sign * (p.y / 10.0) * hw, y: cy)
                }
                ctx.saveGState()
                ctx.addPath(legShape)
                ctx.clip()
                for region in skin.regions where region.space == armSpace { drawRegion(in: ctx, region, srgb: srgb, map: map) }
                for mark in skin.marks where mark.space == armSpace { drawMark(in: ctx, mark, srgb: srgb, map: map) }
                ctx.restoreGState()
            }

            let cuff = CGRect(x: bottom.x - 7.5, y: bottom.y - 13, width: 15, height: 18)
            let cuffPath = CGPath(roundedRect: cuff, cornerWidth: 6.5, cornerHeight: 6.5, transform: nil)
            if CatSettings.shared.whiteOutline {
                ctx.saveGState()
                ctx.setStrokeColor(blackOutlineColor.cgColor)
                ctx.setLineWidth(blackOutlineWidth * 1.8)
                ctx.setLineCap(.round)
                ctx.addArc(center: CGPoint(x: bottom.x, y: bottom.y - 1.5), radius: 7.2, startAngle: 0.15, endAngle: .pi - 0.15, clockwise: false)
                ctx.strokePath()
                ctx.restoreGState()
            }
            let sitPawCol = skin.partGradients[armSpace.rawValue]?.to ?? pal.paws
            ctx.setFillColor(sc(sitPawCol, skin).cgColor)
            ctx.addPath(cuffPath)
            ctx.fillPath()
        }
        let lineColor = isClassicBlackRim(skin) ? blackOutlineColor.withAlphaComponent(0.75) : sc(pal.crease, skin)
        ctx.setStrokeColor(lineColor.cgColor)
        ctx.setLineWidth(1.45)
        ctx.setLineCap(.round)

        // Outer separation crease
        ctx.move(to: CGPoint(x: top.x + sign * 8.5, y: top.y))
        ctx.addQuadCurve(
            to: CGPoint(x: bottom.x + sign * 7.5, y: bottom.y - 1),
            control: CGPoint(x: top.x + sign * 9.5, y: (top.y + bottom.y) * 0.5)
        )
        // Inner separation crease
        ctx.move(to: CGPoint(x: top.x - sign * 7.0, y: top.y + 4))
        ctx.addQuadCurve(
            to: CGPoint(x: bottom.x - sign * 6.0, y: bottom.y - 1),
            control: CGPoint(x: top.x - sign * 6.5, y: (top.y + bottom.y) * 0.5)
        )
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Smooth tapered limb + plump rounded paw (solid legs, white socks OR colour-point cream-to-espresso socks!)
    private static func drawLimb(
        in ctx: CGContext,
        start: CGPoint,
        control: CGPoint,
        end: CGPoint,
        startWidth: CGFloat,
        endWidth: CGFloat,
        outlineOnLeftSide: Bool,
        outlineAlpha: CGFloat,
        skin: SkinSpec,
        frontPaw: Bool = false,
        outlineOnly: Bool = false
    ) {
        let pal = skin.palette
        let steps = 14
        var leftEdge: [CGPoint] = []
        var rightEdge: [CGPoint] = []

        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = quadPoint(start, control, end, t: t)
            let tan = quadTangent(start, control, end, t: t)
            let len = max(0.001, hypot(tan.x, tan.y))
            let nx = -tan.y / len
            let ny = tan.x / len
            let halfW = (startWidth + (endWidth - startWidth) * t) * 0.5
            leftEdge.append(CGPoint(x: p.x + nx * halfW, y: p.y + ny * halfW))
            rightEdge.append(CGPoint(x: p.x - nx * halfW, y: p.y - ny * halfW))
        }

        let limbPath = CGMutablePath()
        limbPath.move(to: leftEdge[0])
        for pt in leftEdge.dropFirst() { limbPath.addLine(to: pt) }
        for pt in rightEdge.reversed() { limbPath.addLine(to: pt) }
        let tangent = quadTangent(start, control, end, t: 0)
        let length = max(0.001, hypot(tangent.x, tangent.y))
        limbPath.addQuadCurve(to: leftEdge[0], control: CGPoint(
            x: start.x - tangent.x/length*startWidth*0.5,
            y: start.y - tangent.y/length*startWidth*0.5))
        limbPath.closeSubpath()

        let pawR = endWidth * 0.58
        let pawRect = CGRect(x: end.x - pawR, y: end.y - pawR * 0.85, width: pawR * 2, height: pawR * 1.7)
        let lineColor = pal.outline ?? pal.crease

        if outlineOnly {
            guard CatSettings.shared.whiteOutline else { return }
            ctx.saveGState()
            ctx.setStrokeColor(blackOutlineColor.cgColor)
            ctx.setLineWidth(blackOutlineWidth * 2.0)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            if leftEdge.count > 1 {
                ctx.move(to: leftEdge[0])
                for idx in 1..<leftEdge.count { ctx.addLine(to: leftEdge[idx]) }
                ctx.strokePath()
            }
            if rightEdge.count > 1 {
                ctx.move(to: rightEdge[0])
                for idx in 1..<rightEdge.count { ctx.addLine(to: rightEdge[idx]) }
                ctx.strokePath()
            }
            ctx.strokeEllipse(in: pawRect)
            ctx.restoreGState()
            return
        }

        let srgb = usesSRGB(skin)
        let cs = skinColorSpace(skin)
        ctx.saveGState()
        if let point = pal.points {
            // Colour-point chocolate-dipped socks gradient along the limb!
            // Starts transparent at shoulder (0.0) so it melts 100% seamlessly into the creamy chest!
            let mid = pal.pointsMid ?? point
            ctx.saveGState()
            ctx.addPath(limbPath)
            ctx.clip()
            let colors = [
                sc(pal.body, 0.0, skin).cgColor,
                sc(pal.body, skin).cgColor,
                sc(mid, skin).cgColor,
                sc(point, skin).cgColor
            ] as CFArray
            if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 0.16, 0.48, 0.78]) {
                ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsAfterEndLocation])
            }
            ctx.restoreGState()

            // Solid rich espresso-chocolate rounded paw tip (no winding-rule overlap artifacts!)
            ctx.setFillColor(sc(pal.paws, skin).cgColor)
            ctx.fillEllipse(in: pawRect)

            // Clean outer edge outline on the arm (fading in below shoulder) so it reads crisply over light backgrounds
            ctx.setStrokeColor(sc(lineColor, 0.72, skin).cgColor)
            ctx.setLineWidth(1.25)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let outerEdge = outlineOnLeftSide ? rightEdge : leftEdge
            if outerEdge.count > 4 {
                ctx.move(to: outerEdge[3])
                for idx in 4..<(outerEdge.count - 1) { ctx.addLine(to: outerEdge[idx]) }
                ctx.strokePath()
            }
        } else {
            let isLeftArm = frontPaw && !outlineOnLeftSide
            let limbSpace: SkinSpace = frontPaw ? (isLeftArm ? .leftArm : .rightArm) : .hindLeg
            let limbBaseCol = frontPaw ? pal.legs : (pal.hindLeg ?? pal.legs)
            let limbPawCol = frontPaw ? pal.paws : (pal.hindPaw ?? pal.paws)
            ctx.setFillColor(sc(limbBaseCol, skin).cgColor)
            ctx.addPath(limbPath)
            if let limbGrad = skin.partGradients[limbSpace.rawValue] {
                ctx.saveGState(); ctx.clip()
                drawClampedPartGradient(in: ctx, limbGrad, start: start, end: end, srgb: srgb)
                ctx.restoreGState()
            } else if frontPaw, let chest = pal.belly, chest != limbBaseCol {
                // White chest fading into the leg colour along the first 30% of the arm.
                ctx.saveGState(); ctx.clip()
                let colors = [sc(chest, skin).cgColor, sc(limbBaseCol, skin).cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 0.30]) {
                    ctx.drawLinearGradient(gradient, start: start, end: end,
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
                ctx.restoreGState()
            } else { ctx.fillPath() }
            if skin.hasPartArt(limbSpace) {
                let sideSign: CGFloat = isLeftArm ? 1.0 : -1.0
                let map: (CGPoint) -> CGPoint = { pt in
                    let t = max(0, min(1, pt.x / 100.0))
                    let p = quadPoint(start, control, end, t: t)
                    let tan = quadTangent(start, control, end, t: t)
                    let len = max(0.001, hypot(tan.x, tan.y))
                    let nx = -tan.y / len, ny = tan.x / len
                    let halfW = (startWidth + (endWidth - startWidth) * t) * 0.5
                    let off = sideSign * (pt.y / 10.0) * halfW
                    return CGPoint(x: p.x + nx * off, y: p.y + ny * off)
                }
                ctx.saveGState()
                ctx.addPath(limbPath)
                ctx.clip()
                for region in skin.regions where region.space == limbSpace { drawRegion(in: ctx, region, srgb: srgb, map: map) }
                for mark in skin.marks where mark.space == limbSpace { drawMark(in: ctx, mark, srgb: srgb, map: map) }
                ctx.restoreGState()
            }
            if limbPawCol == limbBaseCol { ctx.setFillColor(sc(limbPawCol, skin).cgColor); ctx.fillEllipse(in: pawRect) }
            else {
                let cuff = CGMutablePath()
                let first = Int(CGFloat(steps) * 0.72)
                cuff.move(to: leftEdge[first])
                for pt in leftEdge.dropFirst(first + 1) { cuff.addLine(to: pt) }
                for pt in rightEdge.dropFirst(first).reversed() { cuff.addLine(to: pt) }
                cuff.closeSubpath()
                ctx.setFillColor(sc(limbPawCol, skin).cgColor); ctx.addPath(cuff); ctx.fillPath()
                ctx.fillEllipse(in: pawRect)
            }
        }

        // Crisp separation stroke along upper-to-mid arm where it crosses the torso
        let highlightEdge = outlineOnLeftSide ? leftEdge : rightEdge
        if highlightEdge.count > 6 {
            let strokeColor = skin.colorpoint
                ? sc(lineColor, outlineAlpha * 0.78, skin)
                : sc(pal.crease, outlineAlpha * 0.9, skin)
            ctx.setStrokeColor(strokeColor.cgColor)
            ctx.setLineWidth(1.35)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let startIdx = 2
            let endIdx = Int(CGFloat(highlightEdge.count - 1) * 0.68)
            ctx.move(to: highlightEdge[startIdx])
            for idx in (startIdx + 1)...endIdx {
                ctx.addLine(to: highlightEdge[idx])
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    // MARK: - Floating Mechanical Keycap Popups

    private static var keycapLabelCache: [String: (attr: NSAttributedString, size: CGSize)] = [:]

    private static func cachedKeycapLabel(_ text: String) -> (attr: NSAttributedString, size: CGSize) {
        if let hit = keycapLabelCache[text] { return hit }
        if keycapLabelCache.count > 128 { keycapLabelCache.removeAll(keepingCapacity: true) }
        let fontSize: CGFloat = text.count <= 1 ? 11.5 : 10.0
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: NSColor(calibratedRed: 0.12, green: 0.12, blue: 0.14, alpha: 1.0)
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let entry = (attr: attrStr, size: attrStr.size())
        keycapLabelCache[text] = entry
        return entry
    }

    private static func drawFloatingKeycaps(in ctx: CGContext, physics: CatPhysics, flipped: Bool = false) {
        let baseShadowColor = NSColor(calibratedRed: 0.15, green: 0.15, blue: 0.17, alpha: 0.95).cgColor
        let faceColor = NSColor(calibratedRed: 0.975, green: 0.972, blue: 0.952, alpha: 1.0).cgColor
        let strokeColor = NSColor(calibratedRed: 0.16, green: 0.16, blue: 0.18, alpha: 1.0).cgColor
        for badge in physics.floatingKeycaps {
            let progress = badge.age / badge.lifetime
            // Spring pop-in scale (starts crisp and readable immediately!)
            let scale: CGFloat
            if badge.age < 0.09 {
                let t = badge.age / 0.09
                scale = 0.72 + 0.38 * sin(t * .pi * 0.65)
            } else if badge.age < 0.18 {
                let t = (badge.age - 0.09) / 0.09
                scale = 1.10 - 0.10 * t
            } else {
                scale = 1.0
            }

            let alpha: CGFloat = progress < 0.62 ? 1.0 : max(0, 1.0 - (progress - 0.62) / 0.38)

            let cached = cachedKeycapLabel(badge.label)
            let attrStr = cached.attr
            let strSize = cached.size
            let w: CGFloat = max(23, ceil(strSize.width) + 12)
            let h: CGFloat = 22

            ctx.saveGState()
            ctx.setAlpha(alpha)
            ctx.translateBy(x: badge.position.x, y: badge.position.y)
            ctx.rotate(by: badge.rotation)
            ctx.scaleBy(x: flipped ? -scale : scale, y: scale)

            // 3D bottom keycap edge / shadow
            let baseRect = CGRect(x: -w * 0.5, y: -h * 0.5 + 2.5, width: w, height: h)
            let basePath = CGPath(roundedRect: baseRect, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
            ctx.setFillColor(baseShadowColor)
            ctx.addPath(basePath)
            ctx.fillPath()

            // Crisp white mechanical keycap top face
            let faceRect = CGRect(x: -w * 0.5, y: -h * 0.5, width: w, height: h)
            let facePath = CGPath(roundedRect: faceRect, cornerWidth: 5.2, cornerHeight: 5.2, transform: nil)
            ctx.setFillColor(faceColor)
            ctx.addPath(facePath)
            ctx.fillPath()

            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(1.45)
            ctx.addPath(facePath)
            ctx.strokePath()

            // Centered bold key label
            let drawPt = CGPoint(x: -strSize.width * 0.5, y: -strSize.height * 0.5 - 0.5)
            NSGraphicsContext.saveGraphicsState()
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.current = nsCtx
            attrStr.draw(at: drawPt)
            NSGraphicsContext.restoreGraphicsState()

            ctx.restoreGState()
        }
    }

    // MARK: - Subtle Petting Sparkles & Sleep Z

    private static func drawSparkles(in ctx: CGContext, physics: CatPhysics, eyeTheme: EyeColorTheme, flipped: Bool = false) {
        for sp in physics.sparkles {
            let p = sp.age / sp.lifetime
            let alpha = sin(min(1.0, p) * .pi)
            ctx.saveGState()
            ctx.setAlpha(alpha * 0.85)
            if sp.isSleepZ {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11 + p * 3, weight: .bold),
                    .foregroundColor: eyeTheme.primaryColor
                ]
                let zStr = NSAttributedString(string: "z", attributes: attrs)
                NSGraphicsContext.saveGraphicsState()
                if flipped {
                    let zW = zStr.size().width
                    ctx.translateBy(x: sp.position.x + zW * 0.5, y: sp.position.y)
                    ctx.scaleBy(x: -1, y: 1)
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                    zStr.draw(at: CGPoint(x: -zW * 0.5, y: 0))
                } else {
                    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                    zStr.draw(at: sp.position)
                }
                NSGraphicsContext.restoreGraphicsState()
            } else {
                // Tiny glowing chartreuse 4-point star
                let r: CGFloat = 3.5 + p * 1.5
                ctx.translateBy(x: sp.position.x, y: sp.position.y)
                ctx.setFillColor(eyeTheme.primaryColor.cgColor)
                let star = CGMutablePath()
                star.move(to: CGPoint(x: 0, y: -r))
                star.addQuadCurve(to: CGPoint(x: r, y: 0), control: CGPoint(x: 0.8, y: -0.8))
                star.addQuadCurve(to: CGPoint(x: 0, y: r), control: CGPoint(x: 0.8, y: 0.8))
                star.addQuadCurve(to: CGPoint(x: -r, y: 0), control: CGPoint(x: -0.8, y: 0.8))
                star.addQuadCurve(to: CGPoint(x: 0, y: -r), control: CGPoint(x: -0.8, y: -0.8))
                star.closeSubpath()
                ctx.addPath(star)
                ctx.fillPath()
            }
            ctx.restoreGState()
        }
    }

    // MARK: - Non-Intrusive Permission Pill

    private static func drawPermissionPill(in ctx: CGContext, text: String) {
        let r = permissionPillRect
        let path = CGPath(roundedRect: r, cornerWidth: 11, cornerHeight: 11, transform: nil)

        ctx.saveGState()
        ctx.setFillColor(NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.13, alpha: 0.90).cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setStrokeColor(NSColor(calibratedRed: 0.79, green: 0.95, blue: 0.25, alpha: 0.90).cgColor)
        ctx.setLineWidth(1.2)
        ctx.addPath(path)
        ctx.strokePath()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor(calibratedRed: 0.95, green: 0.97, blue: 0.90, alpha: 1.0)
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let sz = str.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        str.draw(at: CGPoint(x: r.midX - sz.width * 0.5, y: r.midY - sz.height * 0.5 - 0.5))
        NSGraphicsContext.restoreGraphicsState()

        ctx.restoreGState()
    }

    // MARK: - Geometry & Color Helpers

    private static func keycapLegend(_ key: PhysicalKey) -> String {
        switch key {
        case .escape: return "ESC"
        case .tab: return "⇥"
        case .capsLock: return "⇪"
        case .leftShift, .rightShift: return "⇧"
        case .leftControl, .rightControl: return "⌃"
        case .leftOption, .rightOption: return "⌥"
        case .leftCommand, .rightCommand: return "⌘"
        case .backspace: return "⌫"
        case .enter: return "↵"
        case .space: return ""
        default: return key.badgeLabel
        }
    }

    private static func quadPoint(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, t: CGFloat) -> CGPoint {
        let mt = 1 - t
        return CGPoint(
            x: mt * mt * p0.x + 2 * mt * t * p1.x + t * t * p2.x,
            y: mt * mt * p0.y + 2 * mt * t * p1.y + t * t * p2.y
        )
    }

    private static func quadTangent(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, t: CGFloat) -> CGPoint {
        let mt = 1 - t
        return CGPoint(
            x: 2 * mt * (p1.x - p0.x) + 2 * t * (p2.x - p1.x),
            y: 2 * mt * (p1.y - p0.y) + 2 * t * (p2.y - p1.y)
        )
    }

    private static func roundedQuadPath(
        tl: CGPoint, tr: CGPoint, br: CGPoint, bl: CGPoint, radius: CGFloat
    ) -> CGPath {
        let p = CGMutablePath()
        let midTop = CGPoint(x: (tl.x + tr.x) * 0.5, y: (tl.y + tr.y) * 0.5)
        p.move(to: midTop)
        p.addArc(tangent1End: tr, tangent2End: br, radius: radius)
        p.addArc(tangent1End: br, tangent2End: bl, radius: radius)
        p.addArc(tangent1End: bl, tangent2End: tl, radius: radius)
        p.addArc(tangent1End: tl, tangent2End: tr, radius: radius)
        p.closeSubpath()
        return p
    }

    /// HSV → RGB, used by the keyboard marquee for its one-hue-cycle-per-sweep backlight.
    private static func hsvColor(hue h: CGFloat, saturation s: CGFloat, value v: CGFloat) -> NSColor {
        var hue = h.truncatingRemainder(dividingBy: 1.0)
        if hue < 0 { hue += 1 }
        let c = v * s
        let x = c * (1 - abs((hue * 6.0).truncatingRemainder(dividingBy: 2.0) - 1))
        let m = v - c
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        switch Int(hue * 6.0) % 6 {
        case 0: r = c; g = x
        case 1: r = x; g = c
        case 2: g = c; b = x
        case 3: g = x; b = c
        case 4: r = x; b = c
        default: r = c; b = x
        }
        return NSColor(calibratedRed: r + m, green: g + m, blue: b + m, alpha: 1.0)
    }

    private static func blendColor(_ a: NSColor, _ b: NSColor, t: CGFloat) -> NSColor {
        let ca = a.usingColorSpace(.deviceRGB) ?? a
        let cb = b.usingColorSpace(.deviceRGB) ?? b
        let clamped = max(0, min(1, t))
        return NSColor(
            calibratedRed: ca.redComponent + (cb.redComponent - ca.redComponent) * clamped,
            green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * clamped,
            blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * clamped,
            alpha: ca.alphaComponent + (cb.alphaComponent - ca.alphaComponent) * clamped
        )
    }

    private static func drawRadialGlow(in ctx: CGContext, center: CGPoint, radius: CGFloat, color: NSColor) {
        if let mask = radialGlowMask {
            let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            ctx.saveGState()
            ctx.clip(to: rect, mask: mask)
            ctx.setFillColor(color.cgColor)
            ctx.fill(rect)
            ctx.restoreGState()
            return
        }
        let colors = [color.cgColor, color.withAlphaComponent(0.0).cgColor] as CFArray
        let locs: [CGFloat] = [0.0, 1.0]
        if let grad = CGGradient(colorsSpace: rgbColorSpace, colors: colors, locations: locs) {
            ctx.saveGState()
            ctx.drawRadialGradient(
                grad,
                startCenter: center, startRadius: 0,
                endCenter: center, endRadius: radius,
                options: []
            )
            ctx.restoreGState()
        }
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private static func lerpPt(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private static func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = max(0, min(1, (x - edge0) / max(0.0001, edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }
    // MARK: - Universal Native-Face Scruff-Lifted Drag Pose (ALL Non-Douni Skins!)

    /// Lifts ANY standard or custom `.kurocat` cat by the scruff of its neck:
    /// keeps the cat's OWN authentic KuroCat face, head shape, 3D ears, markings, whiskers, nose/mouth, eyes & decorations
    /// cleanly in front, while its neck & back arch behind as if held by the scruff, 4 seamlessly attached chubby paws
    /// Universal Front-Facing Long-Cat Scruff-Lifted Drag Pose:
    /// 1:1 front-view body & arm mapping so every built-in, custom .kurocat, calico, tuxedo, vest, and Paint Studio skin
    /// preserves its exact color blocks with zero side-view scramble!
    static func drawNativeScruffDragCat(
        in ctx: CGContext,
        physics: CatPhysics,
        skin: SkinSpec,
        eyeTheme: EyeColorTheme,
        lift: CGFloat,
        kbSkin: KeyboardSkinSpec = CatSettings.shared.activeKeyboardSkin,
        keyboardTheme: KeyboardTheme = CatSettings.shared.keyboardTheme,
        showKeyLegends: Bool = CatSettings.shared.showKeyLegends,
        flipped: Bool = CatSettings.shared.flipHorizontal,
        keyboardMarquee: Bool = CatSettings.shared.keyboardMarquee,
        overrideSkinIris: Bool = false
    ) {
        let carry = smoothstep(0.0, 0.90, lift)
        let liftS = smoothstep(0.0, 1.0, lift)
        let startle: CGFloat
        if physics.isScruffDragging {
            if physics.scruffHoldTime < 0.14 {
                startle = 1.0
            } else {
                startle = max(0, 1.0 - (physics.scruffHoldTime - 0.14) / 0.08)
            }
        } else {
            startle = (physics.scruffDropTimer > 0.01) ? min(1.0, physics.scruffDropTimer / 0.12) : 1.0
        }

        // Lively 2D drag inertia: limbs, lower torso & tail trail behind fast motion and rebound softly!
        let swingH = max(-1.0, min(1.0, physics.scruffSwing.value))
        let swingY = max(-0.92, min(0.92, physics.scruffSwingY.value))
        let tailSwing = max(-1.25, min(1.25, physics.scruffTailSwing.value))
        let idleSway = sin(physics.time * 4.2) * 0.045 * (1.0 - startle)
        let limbSwing = max(-0.82, min(0.82, swingH * 0.85)) * (1.0 - startle * 0.45) + idleSway
        let upBillow = max(0, -swingY)

        let pal = skin.palette
        let bd = build(skin)
        let hs = skin.shape.headScale
        let bw = skin.shape.bodyWidth
        let nw = skin.shape.neckWidth
        let isBlackRim = isClassicBlackRim(skin)
        let srgb = usesSRGB(skin)
        let limbInk = isBlackRim
            ? NSColor(calibratedWhite: 0.94, alpha: 0.28)
            : (pal.outline.map { sc($0, skin) } ?? NSColor(calibratedRed: 0.18, green: 0.15, blue: 0.12, alpha: 0.26))

        // Build- & shape-adaptive long-cat proportions: sleek stretches into a slim liquid noodle;
        // chubby hangs rounder with a plush pear-shaped tummy and stubbier paws.
        let isSleek = (skin.shape.build == .sleek)
        let plump = max(-0.35, min(0.38, (bw - 1.0) + (isSleek ? -0.15 : 0.0)))
        let limbWScale = max(0.72, min(1.30, (bd.limbStartW / 19.0) * (1.0 + plump * 0.62)))
        let limbLenScale = max(0.84, min(1.18, 1.0 - plump * 0.28 + (isSleek ? 0.07 : 0.0)))

        let baseShiftX = physics.bodyShiftX.value + swingH * 10.0
        let liftY = -liftS * 12.0 + sin(physics.time * 3.8) * 2.0 * (1.0 - startle) + swingY * 5.0
        let headCenter = CGPoint(
            x: 180.0 + baseShiftX,
            y: lerp(94.0, 108.0, startle) + liftY + (hs - 1.0) * 6.0
        )

        let cheekHalfW = bd.cheekHalfW * skin.shape.cheekFullness * hs
        let crownY = bd.crownBaseY * hs
        let cheekY = bd.cheekY * hs
        let chinY = 33.0 * hs

        // Soft lifted scruff fur gather right between the ears (gentle rounded pinch — never pointy, never overlaps ears!)
        let scruffTuftH = lerp(6.2, 3.8, startle) * hs
        let scruffPinch = CGPoint(x: headCenter.x, y: headCenter.y + crownY - scruffTuftH)

        // Stretched hanging torso dimensions & soft spinal lag curve
        let torsoLen = lerp(124.0 - plump * 18.0 + (isSleek ? 10.0 : 0.0), 104.0 - plump * 12.0, startle) * (1.0 + swingY * 0.08)
        let torsoBottomY = headCenter.y + torsoLen
        let hipLagX = (swingH * 22.0 + idleSway * 16.0) * (1.0 - startle * 0.35)

        let neckHalfW = max(18.0 * hs, (cheekHalfW - bd.neckPinchX * hs) * nw)
        let waistHalfW = bd.waistCtrlW * bw * lerp(0.84 + plump * 0.24, 0.92 + plump * 0.20, startle)
        let hipHalfW = bd.hipHalfW * bw * lerp(0.95 + plump * 0.26, 1.00 + plump * 0.20, startle)
        let bottomDip: CGFloat = 12.0 + max(0.0, plump) * 14.0
        let rumpCenterX = headCenter.x + hipLagX

        func rot(_ pt: CGPoint, around pivot: CGPoint, angle: CGFloat) -> CGPoint {
            let dx = pt.x - pivot.x, dy = pt.y - pivot.y
            let c = cos(angle), s = sin(angle)
            return CGPoint(x: pivot.x + dx * c - dy * s, y: pivot.y + dx * s + dy * c)
        }

        // 1. Unified front-facing long-cat silhouette: subtle lifted scruff tuft between ears + native cheeks + seamless stretched torso
        let longCatPath = CGMutablePath()
        do {
            let tuftBaseX = min(12.5 * hs, cheekHalfW * 0.31)
            let rCheekX = headCenter.x + cheekHalfW
            let lCheekX = headCenter.x - cheekHalfW
            let cheekPosY = headCenter.y + cheekY
            let neckCtrlY = headCenter.y + bd.neckCtrlY * hs
            let waistY = headCenter.y + torsoLen * 0.48
            let hipY = torsoBottomY - 14.0
            let waistCenterX = headCenter.x + hipLagX * 0.34
            let botHalf = hipHalfW * 0.62

            longCatPath.move(to: scruffPinch)
            longCatPath.addCurve(
                to: CGPoint(x: headCenter.x + tuftBaseX, y: headCenter.y + crownY + 0.5 * hs),
                control1: CGPoint(x: headCenter.x + tuftBaseX * 0.56, y: scruffPinch.y + scruffTuftH * 0.06),
                control2: CGPoint(x: headCenter.x + tuftBaseX * 0.80, y: headCenter.y + crownY - scruffTuftH * 0.14)
            )
            longCatPath.addCurve(
                to: CGPoint(x: rCheekX, y: cheekPosY),
                control1: CGPoint(x: headCenter.x + bd.crownCtrlW * hs, y: headCenter.y + crownY),
                control2: CGPoint(x: rCheekX + 1.5 * hs, y: headCenter.y + bd.cheekCtrlTopY * hs)
            )
            longCatPath.addCurve(
                to: CGPoint(x: rumpCenterX + hipHalfW, y: hipY),
                control1: CGPoint(x: headCenter.x + neckHalfW, y: neckCtrlY),
                control2: CGPoint(x: waistCenterX + waistHalfW, y: waistY)
            )
            longCatPath.addCurve(
                to: CGPoint(x: rumpCenterX, y: torsoBottomY + bottomDip),
                control1: CGPoint(x: rumpCenterX + hipHalfW * 0.96, y: torsoBottomY + bottomDip * 0.55),
                control2: CGPoint(x: rumpCenterX + botHalf, y: torsoBottomY + bottomDip)
            )
            longCatPath.addCurve(
                to: CGPoint(x: rumpCenterX - hipHalfW, y: hipY),
                control1: CGPoint(x: rumpCenterX - botHalf, y: torsoBottomY + bottomDip),
                control2: CGPoint(x: rumpCenterX - hipHalfW * 0.96, y: torsoBottomY + bottomDip * 0.55)
            )
            longCatPath.addCurve(
                to: CGPoint(x: lCheekX, y: cheekPosY),
                control1: CGPoint(x: waistCenterX - waistHalfW, y: waistY),
                control2: CGPoint(x: headCenter.x - neckHalfW, y: neckCtrlY)
            )
            longCatPath.addCurve(
                to: CGPoint(x: headCenter.x - tuftBaseX, y: headCenter.y + crownY + 0.5 * hs),
                control1: CGPoint(x: lCheekX - 1.5 * hs, y: headCenter.y + bd.cheekCtrlTopY * hs),
                control2: CGPoint(x: headCenter.x - bd.crownCtrlW * hs, y: headCenter.y + crownY)
            )
            longCatPath.addCurve(
                to: scruffPinch,
                control1: CGPoint(x: headCenter.x - tuftBaseX * 0.80, y: headCenter.y + crownY - scruffTuftH * 0.14),
                control2: CGPoint(x: headCenter.x - tuftBaseX * 0.56, y: scruffPinch.y + scruffTuftH * 0.06)
            )
            longCatPath.closeSubpath()
        }

        // Exact 1:1 front-view body mapping: seated body y in [-98..+12] stretches smoothly along the hanging torso
        // and follows both body width envelope & spinal sway so every calico/tuxedo/vest/brush pattern bends cleanly!
        let dragBodyMap: (CGPoint) -> CGPoint = { pt in
            let u = (pt.y + 98.0) / 110.0
            let uC = max(0.0, min(1.15, u))
            let ySpan = (torsoBottomY + bottomDip * 0.78) - headCenter.y
            let mappedY = headCenter.y + u * ySpan
            let baseRefW = max(1.0, bd.hipHalfW * bw)
            let targetW = lerp(waistHalfW / max(1.0, bd.waistCtrlW * bw), hipHalfW / baseRefW, smoothstep(0.35, 0.95, uC))
            let wScale = lerp(1.0, targetW, smoothstep(0.18, 0.55, uC))
            let swayX = hipLagX * uC * uC
            return CGPoint(x: headCenter.x + pt.x * bw * wScale + swayX, y: mappedY)
        }

        // 2. Dangling limp tail emerging from lower-right behind the hip with graceful outward separation from right hind paw
        let tailPivot = CGPoint(x: rumpCenterX + hipHalfW * 0.60, y: torsoBottomY - 16.0)
        let tailLen: CGFloat = 76.0 * skin.shape.tailLength * (1.0 + swingY * 0.14)
        let tailW: CGFloat = max(8.0, bd.tailWidth * skin.shape.tailThickness * 1.08)
        let rawTailAng = (tailSwing * (1.0 - startle * 0.25) + idleSway * 1.5) * 0.85
        let tailAng = max(-1.05, min(0.75, rawTailAng))
        let baseC1 = CGPoint(x: tailPivot.x + 26 + upBillow * 10, y: tailPivot.y + tailLen * 0.22 - upBillow * 10)
        let baseC2 = CGPoint(x: tailPivot.x + 36 + upBillow * 18, y: tailPivot.y + tailLen * 0.64 - upBillow * 26)
        let baseTip = CGPoint(x: tailPivot.x + 24 + upBillow * 24, y: tailPivot.y + tailLen - upBillow * 40)
        let tailC1 = rot(baseC1, around: tailPivot, angle: tailAng * 0.45)
        let tailC2 = rot(baseC2, around: tailPivot, angle: tailAng * 0.92)
        let tailTip = rot(baseTip, around: tailPivot, angle: tailAng * 1.26)
        let tailCurvePath = CGMutablePath()
        tailCurvePath.move(to: tailPivot)
        tailCurvePath.addCurve(to: tailTip, control1: tailC1, control2: tailC2)

        // 3. Four symmetric front-facing dangling limbs:
        //    - Front arms root snugly along the outer shoulder slopes and drape softly downward/slightly inward,
        //      leaving the central chest 100% unobstructed for vests/bibs/calico/brush art!
        //    - Hind legs emerge cleanly from the lower rounded belly hem with soft natural splay.
        struct DragLimb {
            let root, tip: CGPoint
            let startW, endW: CGFloat
            let bendX: CGFloat
            let armSpace: SkinSpace?
            let isBehindBody: Bool
        }
        func makeLimb(
            rootA: CGPoint, tipA: CGPoint,
            rootB: CGPoint, tipB: CGPoint,
            w0: CGFloat, w1: CGFloat,
            bendX: CGFloat, swingScale: CGFloat, splayDir: CGFloat,
            armSpace: SkinSpace? = nil,
            isBehindBody: Bool = false
        ) -> DragLimb {
            let r = lerpPt(rootA, rootB, startle)
            let baseTip = lerpPt(tipA, tipB, startle)
            let lenFactor: CGFloat = (1.0 + swingY * 0.16) * limbLenScale
            let stretched = CGPoint(
                x: r.x + (baseTip.x - r.x) * lenFactor,
                y: r.y + (baseTip.y - r.y) * lenFactor - upBillow * 6.0
            )
            let ang = limbSwing * swingScale + upBillow * 0.20 * splayDir
            let t = rot(stretched, around: r, angle: ang)
            let dynBendX = bendX + limbSwing * 11.0 * swingScale
            return DragLimb(root: r, tip: t, startW: w0 * limbWScale, endW: w1 * limbWScale, bendX: dynBendX, armSpace: armSpace, isBehindBody: isBehindBody)
        }

        let shoulderY = headCenter.y + 42.0 * hs
        // Tuck front-arm roots cleanly INSIDE the torso silhouette so shoulders NEVER bulge outside the body!
        let shoulderInX = max(12.0 * hs, min(neckHalfW * 0.72, waistHalfW * 0.56))
        let armLen: CGFloat = 56.0
        let frontLeftLimb = makeLimb(
            rootA: CGPoint(x: headCenter.x - shoulderInX + hipLagX * 0.16, y: shoulderY),
            tipA: CGPoint(x: headCenter.x - shoulderInX + 1.5 - carry * 20.0 + hipLagX * 0.30, y: shoulderY + armLen + carry * 4.0),
            rootB: CGPoint(x: headCenter.x - shoulderInX + hipLagX * 0.12, y: shoulderY + 3.0),
            tipB: CGPoint(x: headCenter.x - shoulderInX - 4.0 - carry * 20.0 + hipLagX * 0.22, y: shoulderY + armLen * 0.84 + carry * 4.0),
            w0: 13.6, w1: 12.4, bendX: -1.5, swingScale: 0.42, splayDir: -0.65, armSpace: .leftArm
        )
        let frontRightLimb = makeLimb(
            rootA: CGPoint(x: headCenter.x + shoulderInX + hipLagX * 0.16, y: shoulderY),
            tipA: CGPoint(x: headCenter.x + shoulderInX - 1.5 + carry * 8.0 + hipLagX * 0.30, y: shoulderY + armLen + carry * 4.0),
            rootB: CGPoint(x: headCenter.x + shoulderInX + hipLagX * 0.12, y: shoulderY + 3.0),
            tipB: CGPoint(x: headCenter.x + shoulderInX + 4.0 + carry * 8.0 + hipLagX * 0.22, y: shoulderY + armLen * 0.84 + carry * 4.0),
            w0: 13.6, w1: 12.4, bendX: 1.5, swingScale: 0.42, splayDir: 0.65, armSpace: .rightArm
        )

        let hindRootX = max(13.0, hipHalfW * 0.42)
        let hindRootY = torsoBottomY + bottomDip * 0.20 - 12.0
        let hindLen: CGFloat = 46.0
        let backLeftLimb = makeLimb(
            rootA: CGPoint(x: rumpCenterX - hindRootX, y: hindRootY),
            tipA: CGPoint(x: rumpCenterX - hindRootX - 2.5, y: hindRootY + hindLen),
            rootB: CGPoint(x: rumpCenterX - hindRootX - 1.0, y: hindRootY - 3.0),
            tipB: CGPoint(x: rumpCenterX - hindRootX - 7.5, y: hindRootY + hindLen * 0.80),
            w0: 15.2, w1: 12.8, bendX: -1.5, swingScale: 0.68, splayDir: -0.65, armSpace: .hindLeg, isBehindBody: true
        )
        let backRightLimb = makeLimb(
            rootA: CGPoint(x: rumpCenterX + hindRootX, y: hindRootY),
            tipA: CGPoint(x: rumpCenterX + hindRootX + 2.5, y: hindRootY + hindLen),
            rootB: CGPoint(x: rumpCenterX + hindRootX + 1.0, y: hindRootY - 3.0),
            tipB: CGPoint(x: rumpCenterX + hindRootX + 7.5, y: hindRootY + hindLen * 0.80),
            w0: 15.2, w1: 12.8, bendX: 1.5, swingScale: 0.68, splayDir: 0.65, armSpace: .hindLeg, isBehindBody: true
        )

        struct LimbGeo {
            let ux, uy, nx, ny, r0, r1: CGFloat
            let p0L, p0R, p1L, p1R, midL, midR, pawC1, pawC2: CGPoint
            let fill, rim, ink: CGPath
        }
        func limbGeo(_ limb: DragLimb) -> LimbGeo {
            let dx = limb.tip.x - limb.root.x, dy = limb.tip.y - limb.root.y
            let len = max(1, hypot(dx, dy))
            let ux = dx / len, uy = dy / len
            let nx = -uy, ny = ux
            let r0 = limb.startW * 0.5, r1 = limb.endW * 0.5
            let p0L = CGPoint(x: limb.root.x + nx * r0, y: limb.root.y + ny * r0)
            let p0R = CGPoint(x: limb.root.x - nx * r0, y: limb.root.y - ny * r0)
            let p1L = CGPoint(x: limb.tip.x + nx * r1, y: limb.tip.y + ny * r1)
            let p1R = CGPoint(x: limb.tip.x - nx * r1, y: limb.tip.y - ny * r1)
            let midL = CGPoint(x: (p0L.x + p1L.x) * 0.5 + limb.bendX * 0.5 + nx * 1.2, y: (p0L.y + p1L.y) * 0.5 + ny * 1.2)
            let midR = CGPoint(x: (p0R.x + p1R.x) * 0.5 + limb.bendX * 0.5 - nx * 1.2, y: (p0R.y + p1R.y) * 0.5 - ny * 1.2)
            let pawC1 = CGPoint(x: p1L.x + ux * r1 * 1.25, y: p1L.y + uy * r1 * 1.25)
            let pawC2 = CGPoint(x: p1R.x + ux * r1 * 1.25, y: p1R.y + uy * r1 * 1.25)

            let rim = CGMutablePath()
            rim.move(to: p0L)
            rim.addQuadCurve(to: p1L, control: midL)
            rim.addCurve(to: p1R, control1: pawC1, control2: pawC2)
            rim.addQuadCurve(to: p0R, control: midR)

            let closed = rim.mutableCopy() ?? CGMutablePath()
            closed.addCurve(
                to: p0L,
                control1: CGPoint(x: p0R.x - ux * r0 * 0.85, y: p0R.y - uy * r0 * 0.85),
                control2: CGPoint(x: p0L.x - ux * r0 * 0.85, y: p0L.y - uy * r0 * 0.85)
            )
            closed.closeSubpath()

            let t0: CGFloat = 0.24
            let omt = 1.0 - t0
            let s0L = CGPoint(
                x: omt * omt * p0L.x + 2 * omt * t0 * midL.x + t0 * t0 * p1L.x,
                y: omt * omt * p0L.y + 2 * omt * t0 * midL.y + t0 * t0 * p1L.y
            )
            let scL = CGPoint(x: omt * midL.x + t0 * p1L.x, y: omt * midL.y + t0 * p1L.y)
            let s0R = CGPoint(
                x: omt * omt * p0R.x + 2 * omt * t0 * midR.x + t0 * t0 * p1R.x,
                y: omt * omt * p0R.y + 2 * omt * t0 * midR.y + t0 * t0 * p1R.y
            )
            let scR = CGPoint(x: omt * midR.x + t0 * p1R.x, y: omt * midR.y + t0 * p1R.y)
            let ink = CGMutablePath()
            ink.move(to: s0L)
            ink.addQuadCurve(to: p1L, control: scL)
            ink.addCurve(to: p1R, control1: pawC1, control2: pawC2)
            ink.addQuadCurve(to: s0R, control: scR)

            return LimbGeo(ux: ux, uy: uy, nx: nx, ny: ny, r0: r0, r1: r1,
                           p0L: p0L, p0R: p0R, p1L: p1L, p1R: p1R, midL: midL, midR: midR,
                           pawC1: pawC1, pawC2: pawC2, fill: closed, rim: rim, ink: ink)
        }

        func drawDragLimb(_ limb: DragLimb) {
            let g = limbGeo(limb)
            ctx.saveGState()
            ctx.addPath(g.fill)
            ctx.clip()
            let cs = skinColorSpace(skin)
            if skin.colorpoint {
                let mid = pal.pointsMid ?? pal.legs
                let pointCol = pal.points ?? pal.paws
                if pointCol == pal.paws {
                    let cols = [sc(pal.body, 0.0, skin).cgColor, sc(pal.body, skin).cgColor, sc(mid, skin).cgColor, sc(pal.paws, skin).cgColor] as CFArray
                    if let grad = CGGradient(colorsSpace: cs, colors: cols, locations: [0.0, 0.16, 0.48, 0.78]) {
                        ctx.drawLinearGradient(grad, start: limb.root, end: limb.tip, options: [.drawsAfterEndLocation])
                    }
                } else {
                    let cols = [sc(pal.body, 0.0, skin).cgColor, sc(pal.body, skin).cgColor, sc(mid, skin).cgColor, sc(pointCol, skin).cgColor, sc(pal.paws, skin).cgColor] as CFArray
                    if let grad = CGGradient(colorsSpace: cs, colors: cols, locations: [0.0, 0.16, 0.46, 0.72, 0.88]) {
                        ctx.drawLinearGradient(grad, start: limb.root, end: limb.tip, options: [.drawsAfterEndLocation])
                    }
                }
            } else if let armSpace = limb.armSpace, let limbGrad = skin.partGradients[armSpace.rawValue] {
                drawClampedPartGradient(in: ctx, limbGrad, start: limb.root, end: limb.tip, srgb: srgb)
            } else if !limb.isBehindBody {
                let legCol = pal.legs
                let pawCol = pal.paws
                if let chest = pal.belly, chest != legCol {
                    if pawCol != legCol {
                        let cols = [sc(chest, skin).cgColor, sc(legCol, skin).cgColor, sc(legCol, skin).cgColor, sc(pawCol, skin).cgColor] as CFArray
                        if let grad = CGGradient(colorsSpace: cs, colors: cols, locations: [0.0, 0.30, 0.68, 0.84]) {
                            ctx.drawLinearGradient(grad, start: limb.root, end: limb.tip, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                        }
                    } else {
                        let cols = [sc(chest, skin).cgColor, sc(legCol, skin).cgColor] as CFArray
                        if let grad = CGGradient(colorsSpace: cs, colors: cols, locations: [0.0, 0.30]) {
                            ctx.drawLinearGradient(grad, start: limb.root, end: limb.tip, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                        }
                    }
                } else if pawCol != legCol {
                    let cols = [sc(legCol, skin).cgColor, sc(legCol, skin).cgColor, sc(pawCol, skin).cgColor] as CFArray
                    if let grad = CGGradient(colorsSpace: cs, colors: cols, locations: [0.0, 0.68, 0.84]) {
                        ctx.drawLinearGradient(grad, start: limb.root, end: limb.tip, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    }
                } else {
                    ctx.setFillColor(sc(legCol, skin).cgColor)
                    ctx.fillPath()
                }
            } else {
                let legCol = pal.hindLeg ?? pal.legs
                let pawCol = pal.hindPaw ?? pal.paws
                let cols = [sc(legCol, skin).cgColor, sc(pawCol, skin).cgColor] as CFArray
                if let grad = CGGradient(colorsSpace: cs, colors: cols, locations: [0.22, 0.75]) {
                    ctx.drawLinearGradient(grad, start: limb.root, end: limb.tip, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }

            // Map custom leftArm / rightArm / hindLeg regions & marks directly onto the dangling limbs!
            if let armSpace = limb.armSpace, skin.hasPartArt(armSpace) {
                let sign: CGFloat = (armSpace == .leftArm) ? -1.0 : ((armSpace == .hindLeg && limb.bendX < 0) ? -1.0 : 1.0)
                let armMap: (CGPoint) -> CGPoint = { p in
                    let t = max(0.0, min(1.0, p.x / 100.0))
                    let omt = 1.0 - t
                    let lx = omt * omt * g.p0L.x + 2 * omt * t * g.midL.x + t * t * g.p1L.x
                    let ly = omt * omt * g.p0L.y + 2 * omt * t * g.midL.y + t * t * g.p1L.y
                    let rx = omt * omt * g.p0R.x + 2 * omt * t * g.midR.x + t * t * g.p1R.x
                    let ry = omt * omt * g.p0R.y + 2 * omt * t * g.midR.y + t * t * g.p1R.y
                    let cx = (lx + rx) * 0.5, cy = (ly + ry) * 0.5
                    let hx = (rx - lx) * 0.5, hy = (ry - ly) * 0.5
                    let u = sign * (p.y / 10.0)
                    return CGPoint(x: cx + hx * u, y: cy + hy * u)
                }
                for region in skin.regions where region.space == armSpace { drawRegion(in: ctx, region, srgb: srgb, map: armMap) }
                for mark in skin.marks where mark.space == armSpace { drawMark(in: ctx, mark, srgb: srgb, map: armMap) }
            }
            ctx.restoreGState()

            // Trimmed open contour + 2 cute toe ticks
            ctx.saveGState()
            ctx.setStrokeColor(limbInk.cgColor)
            ctx.setLineWidth(isBlackRim ? 1.15 : 1.2)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(g.ink)
            ctx.strokePath()
            for side in [-1.0, 1.0] as [CGFloat] {
                let a = CGPoint(x: limb.tip.x + g.nx * side * 2.5 + g.ux * 1.6, y: limb.tip.y + g.ny * side * 2.5 + g.uy * 1.6)
                let b = CGPoint(x: limb.tip.x + g.nx * side * 2.5 + g.ux * (limb.endW * 0.44), y: limb.tip.y + g.ny * side * 2.5 + g.uy * (limb.endW * 0.44))
                ctx.move(to: a); ctx.addLine(to: b)
            }
            ctx.strokePath()
            ctx.restoreGState()
        }

        let catLayerAlpha = smoothstep(0.0, 0.22, lift)
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Gentle pendulum rotation anchored right at the lifted scruff pinch point between the ears!
        let bodyPendulum = max(-0.17, min(0.17, swingH * 0.16)) * smoothstep(0.0, 0.25, lift)
        if abs(bodyPendulum) > 0.001 {
            ctx.translateBy(x: scruffPinch.x, y: scruffPinch.y)
            ctx.rotate(by: bodyPendulum)
            ctx.translateBy(x: -scruffPinch.x, y: -scruffPinch.y)
        }
        if catLayerAlpha < 0.995 {
            ctx.setAlpha(catLayerAlpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        // Pass 0 (ALL skins, when whiteOutline is enabled): unified sticker-style outer white silhouette rim painted FIRST
        if CatSettings.shared.whiteOutline {
            let extraOutlineW: CGFloat = (pal.outline != nil) ? 2.0 : 0.0
            let whiteRimW = blackOutlineWidth * 2.0 + extraOutlineW
            ctx.saveGState()
            ctx.setStrokeColor(blackOutlineColor.cgColor)
            ctx.setLineWidth(tailW + whiteRimW)
            ctx.addPath(tailCurvePath)
            ctx.strokePath()
            ctx.setLineWidth(whiteRimW)
            for l in [backLeftLimb, backRightLimb, frontLeftLimb, frontRightLimb] {
                ctx.addPath(limbGeo(l).rim)
                ctx.strokePath()
            }
            drawEarsLayer(in: ctx, center: headCenter, physics: physics, skin: skin, outlineOnly: true)
            ctx.addPath(longCatPath)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Optional skin-defined dark outer outline (drawn inside the white sticker border)
        if let customOutline = pal.outline {
            ctx.saveGState()
            ctx.setStrokeColor(sc(customOutline, skin).cgColor)
            ctx.setLineWidth(tailW + 2.4)
            ctx.addPath(tailCurvePath)
            ctx.strokePath()
            ctx.setLineWidth(2.4)
            for l in [backLeftLimb, backRightLimb, frontLeftLimb, frontRightLimb] {
                ctx.addPath(limbGeo(l).rim)
                ctx.strokePath()
            }
            ctx.addPath(longCatPath)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 1. Limp drooping/whipping tail behind the lower body
        ctx.saveGState()
        ctx.setLineCap(.round)
        if !isBlackRim && pal.outline == nil {
            ctx.setStrokeColor(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.16).cgColor)
            ctx.setLineWidth(tailW + 2.0)
            ctx.addPath(tailCurvePath)
            ctx.strokePath()
        }
        if let tailGrad = skin.partGradients["tail"] {
            let strokedTail = tailCurvePath.copy(strokingWithWidth: tailW, lineCap: .round, lineJoin: .round, miterLimit: 2)
            ctx.saveGState()
            ctx.addPath(strokedTail)
            ctx.clip()
            drawClampedPartGradient(in: ctx, tailGrad, start: tailPivot, end: tailTip, srgb: srgb)
            ctx.restoreGState()
        } else {
            ctx.setStrokeColor(sc(pal.tail, skin).cgColor)
            ctx.setLineWidth(tailW)
            ctx.addPath(tailCurvePath)
            ctx.strokePath()
        }
        if let stripes = pal.stripes, !isBlackRim && !skin.colorpoint {
            func evalTailPt(_ t: CGFloat) -> CGPoint {
                let u = 1.0 - t
                return CGPoint(
                    x: u*u*u*tailPivot.x + 3*u*u*t*tailC1.x + 3*u*t*t*tailC2.x + t*t*t*tailTip.x,
                    y: u*u*u*tailPivot.y + 3*u*u*t*tailC1.y + 3*u*t*t*tailC2.y + t*t*t*tailTip.y
                )
            }
            ctx.setStrokeColor(sc(stripes, 0.42, skin).cgColor)
            ctx.setLineWidth(tailW * 0.88)
            ctx.setLineCap(.butt)
            for t0 in [0.24, 0.50, 0.74] as [CGFloat] {
                ctx.move(to: evalTailPt(t0))
                ctx.addLine(to: evalTailPt(t0 + 0.09))
                ctx.strokePath()
            }
            ctx.setLineCap(.round)
        }
        if let tipColor = pal.tailTip {
            // Tail tip = last 22% of the tail curve (de Casteljau split at t = 0.78, same as the idle tail tip).
            // A straight chord only touches the curve at the tip and cuts across the bend, so the colour ended up
            // outside the silhouette on the convex side and left fur showing on the inside.
            let tipT: CGFloat = 0.78
            let ta = lerpPt(tailPivot, tailC1, tipT), tb = lerpPt(tailC1, tailC2, tipT), tq = lerpPt(tailC2, tailTip, tipT)
            let td = lerpPt(ta, tb, tipT), te = lerpPt(tb, tq, tipT)
            ctx.setStrokeColor(sc(tipColor, skin).cgColor)
            ctx.setLineWidth(tailW)
            ctx.move(to: lerpPt(td, te, tipT))
            ctx.addCurve(to: tailTip, control1: te, control2: tq)
            ctx.strokePath()
        }
        ctx.restoreGState()


        // 2. Dangling hind legs emerging from the lower belly hem
        drawDragLimb(backLeftLimb)
        drawDragLimb(backRightLimb)

        // 3. Native 3D Ears tucked cleanly behind the head crown (seamless ear bases just like seated mode!)
        drawEarsLayer(in: ctx, center: headCenter, physics: physics, skin: skin)

        // 4. Unified Front-Facing Long-Cat Head + Subtle Scruff Pinch + Stretched Torso
        let headMap: (CGPoint) -> CGPoint = { Self.headPoint($0, skull: false, skin: skin, head: headCenter, physics: physics) }
        let headWhiteMap: (CGPoint) -> CGPoint = { Self.headPoint($0, skull: false, skin: skin, head: headCenter, physics: physics, whiteSurface: true) }
        let skullMap: (CGPoint) -> CGPoint = { Self.headPoint($0, skull: true, skin: skin, head: headCenter, physics: physics) }

        do {
            ctx.saveGState()
            ctx.setFillColor(sc(pal.body, skin).cgColor)
            ctx.addPath(longCatPath)
            ctx.fillPath()
            ctx.addPath(longCatPath)
            ctx.clip()

            if let shade = pal.bodyShade, let grad = cachedBodyShadeGradient(body: pal.body, shade: shade, srgb: srgb) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: headCenter.x, y: headCenter.y - 36),
                                       end: CGPoint(x: rumpCenterX, y: torsoBottomY + bottomDip),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }

            if let bodyGrad = skin.partGradients["body"] {
                ctx.saveGState()
                let bodySide = cachedJawSide(head: false, cheekFullness: skin.shape.cheekFullness)
                ctx.addPath(polyline(bodySide, closed: true, map: headMap))
                ctx.clip()
                drawClampedPartGradient(in: ctx, bodyGrad, start: CGPoint(x: headCenter.x, y: headCenter.y + 20), end: CGPoint(x: rumpCenterX, y: torsoBottomY + bottomDip), srgb: srgb)
                ctx.restoreGState()
            }

            if let headBody = pal.headBody, headBody != pal.body {
                ctx.saveGState()
                let headSide = cachedJawSide(head: true, cheekFullness: skin.shape.cheekFullness)
                ctx.addPath(polyline(headSide, closed: true, map: headMap))
                ctx.clip()
                ctx.setFillColor(sc(headBody, skin).cgColor)
                ctx.addPath(longCatPath)
                ctx.fillPath()
                ctx.restoreGState()
            }

            if let headGrad = skin.partGradients["head"] {
                ctx.saveGState()
                let headSide = cachedJawSide(head: true, cheekFullness: skin.shape.cheekFullness)
                ctx.addPath(polyline(headSide, closed: true, map: headMap))
                ctx.clip()
                drawClampedPartGradient(in: ctx, headGrad, start: CGPoint(x: headCenter.x, y: headCenter.y - 48), end: CGPoint(x: headCenter.x, y: headCenter.y + 40), srgb: srgb)
                ctx.restoreGState()
            }

            // 2.5D Colorpoint face mask (Siamese / Ragdoll)
            if let point = pal.points {
                let mid = pal.pointsMid ?? point
                let pointGrads = cachedPointsGradients(point: point, mid: mid, srgb: srgb)
                ctx.saveGState()
                ctx.translateBy(x: headCenter.x, y: headCenter.y + 3.0)
                ctx.scaleBy(x: 1.22 * hs, y: 0.88 * hs)
                if let g = pointGrads.mask {
                    ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 31.0, options: [.drawsBeforeStartLocation])
                }
                ctx.restoreGState()
            }

            // Curve regions: body regions below jawline first, then skull/head regions above jawline
            let dragBodySide = cachedJawSide(head: false, cheekFullness: skin.shape.cheekFullness)
            for region in skin.regions where region.space == .body {
                ctx.saveGState()
                ctx.addPath(polyline(dragBodySide, closed: true, map: headMap))
                ctx.clip()
                drawRegion(in: ctx, region, srgb: srgb, map: dragBodyMap)
                ctx.restoreGState()
            }
            let dragHeadSide = SkinSpec.jawSide(head: true, cheekFullness: skin.shape.cheekFullness)
            for region in skin.regions where region.space == .head || region.space == .skull {
                ctx.saveGState()
                ctx.addPath(polyline(dragHeadSide, closed: true, map: headMap))
                ctx.clip()
                drawRegion(in: ctx, region, srgb: srgb, map: region.space == .skull ? skullMap : headMap)
                ctx.restoreGState()
            }

            // Marks: preserve skin mark order with body marks clipped below jawline and head/skull marks clipped above jawline
            for mark in skin.marks {
                switch mark.space {
                case .body:
                    ctx.saveGState()
                    ctx.addPath(polyline(dragBodySide, closed: true, map: headMap))
                    ctx.clip()
                    drawMark(in: ctx, mark, srgb: srgb, map: dragBodyMap)
                    ctx.restoreGState()
                case .skull, .head:
                    let skipJawClip = shouldSkipJawHeadClip(mark)
                    let mapFn = mark.space == .skull ? skullMap : (usesStarterMilkSurface(skin, mark) ? headWhiteMap : headMap)
                    if skipJawClip {
                        drawMark(in: ctx, mark, srgb: srgb, map: mapFn)
                    } else {
                        ctx.saveGState()
                        ctx.addPath(polyline(dragHeadSide, closed: true, map: headMap))
                        ctx.clip()
                        drawMark(in: ctx, mark, srgb: srgb, map: mapFn)
                        ctx.restoreGState()
                    }
                default: break
                }
            }
            ctx.restoreGState()

            if !isBlackRim {
                ctx.saveGState()
                ctx.setStrokeColor(pal.outline.map { sc($0, skin).cgColor } ?? NSColor(calibratedRed: 0.18, green: 0.15, blue: 0.12, alpha: 0.22).cgColor)
                ctx.setLineWidth(pal.outline != nil ? 1.5 : 1.05)
                ctx.addPath(longCatPath)
                ctx.strokePath()
                ctx.restoreGState()
            }

            // Subtle soft chin shadow curve (gentle depth cue without cutting a hard ring through solid coats)
            ctx.saveGState()
            ctx.setStrokeColor(isBlackRim
                ? NSColor(calibratedWhite: 1.0, alpha: 0.16).cgColor
                : (pal.outline.map { sc($0, 0.45, skin).cgColor } ?? NSColor(calibratedRed: 0.18, green: 0.15, blue: 0.12, alpha: 0.16).cgColor))
            ctx.setLineWidth(isBlackRim ? 1.05 : 1.0)
            ctx.move(to: CGPoint(x: headCenter.x - cheekHalfW * 0.56, y: headCenter.y + chinY - 2.5 * hs))
            ctx.addQuadCurve(to: CGPoint(x: headCenter.x + cheekHalfW * 0.56, y: headCenter.y + chinY - 2.5 * hs),
                             control: CGPoint(x: headCenter.x, y: headCenter.y + chinY + 3.5 * hs))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 5. Native KuroCat Face Features (normal authentic almond eyes — no round bug-eyes!)
        drawHeadFeatures(
            in: ctx,
            center: headCenter,
            physics: physics,
            eyeTheme: eyeTheme,
            skin: skin,
            scruffStartle: 0,
            scruffWide: 0,
            overrideSkinIris: overrideSkinIris
        )
        if catLayerAlpha < 0.995 {
            ctx.endTransparencyLayer()
            ctx.setAlpha(1.0)
        }

        // 5b. Carry the keyboard and mouse / tablet + middle-gripped stylus with smooth 2D inertia;
        // at lift=0 (carry=0), the transform equals the exact desk coordinates so there is zero pop.
        let worldKeyboardGrip = rot(frontRightLimb.tip, around: scruffPinch, angle: bodyPendulum)
        let worldPointerGrip = rot(frontLeftLimb.tip, around: scruffPinch, angle: bodyPendulum)
        let keyboardHandAngle = atan2(frontRightLimb.tip.y - frontRightLimb.root.y,
                                      frontRightLimb.tip.x - frontRightLimb.root.x) - .pi / 2.0
        let pointerHandAngle = atan2(frontLeftLimb.tip.y - frontLeftLimb.root.y,
                                     frontLeftLimb.tip.x - frontLeftLimb.root.x) - .pi / 2.0
        func carryTransform(from source: CGPoint, to target: CGPoint, angle: CGFloat, draw: () -> Void) {
            let grip = lerpPt(source, target, carry)
            ctx.saveGState()
            ctx.setAlpha(1.0)
            ctx.translateBy(x: scruffPinch.x, y: scruffPinch.y)
            ctx.rotate(by: -bodyPendulum)
            ctx.translateBy(x: -scruffPinch.x, y: -scruffPinch.y)
            ctx.translateBy(x: grip.x, y: grip.y)
            ctx.rotate(by: angle * carry)
            ctx.translateBy(x: -source.x, y: -source.y)
            draw()
            ctx.restoreGState()
        }

        let kbGripDesk = KeyboardLayout.screenQuadPoint(su: 0.24, sv: 0.12)
        carryTransform(from: kbGripDesk, to: worldKeyboardGrip,
                       angle: 0.26 + keyboardHandAngle + bodyPendulum) {
            drawKeyboard(in: ctx, physics: physics, kbSkin: kbSkin,
                         eyeTheme: eyeTheme, showLegends: showKeyLegends,
                         flipped: flipped, marquee: keyboardMarquee)
        }
        let mouseGrip = CGPoint(x: CatPhysics.mouseBaseCenter.x + physics.mouseOffset.point.x,
                                y: CatPhysics.mouseBaseCenter.y + physics.mouseOffset.point.y - 10.0)
        carryTransform(from: mouseGrip, to: worldPointerGrip, angle: -0.18 + pointerHandAngle + bodyPendulum) {
            drawMouse(in: ctx, physics: physics, kbSkin: kbSkin)
        }

        // 6. Dangling front arms hanging over the carried props & gripping barrel/keyboard/mouse!
        if catLayerAlpha < 0.995 {
            ctx.setAlpha(catLayerAlpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        drawDragLimb(frontLeftLimb)
        drawDragLimb(frontRightLimb)

        // 8. Auto-worn 2.5D headphones & floating music notes stay on the cat's head while dragged!
        if physics.musicIntensity > 0.01 {
            drawMusicHeadphones(in: ctx, center: headCenter, physics: physics, eyeTheme: eyeTheme, skin: skin)
        }
        if catLayerAlpha < 0.995 {
            ctx.endTransparencyLayer()
        }

        ctx.restoreGState()
    }
}
