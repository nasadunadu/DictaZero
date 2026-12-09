import Foundation
import AppKit
import AVFoundation

// MARK: - On-Demand Shift-Handover Audio Engine (Zero Idle AVAudioPlayers)

final class PetAudioBank {
    static let shared = PetAudioBank()

    private var duelLaoWuURL: URL?
    private var duelPlayer: AVAudioPlayer?
    private(set) var lastOwnAudioDeadline: CFTimeInterval = 0

    private init() {}

    func reloadAssets() {
        if duelLaoWuURL == nil {
            duelLaoWuURL = Self.locateResource(name: "clack_duel", ext: "m4a")
        }
    }

    var isRecentlyPlayingOwnSound: Bool {
        CACurrentMediaTime() < lastOwnAudioDeadline
    }

    var hasHandoverAudio: Bool {
        reloadAssets()
        return duelLaoWuURL != nil
    }

    func playKeyboardClick(isVoice: Bool = false) {}
    func playMouseClick() {}

    func playHandoverDuelSound() {
        let s = CatSettings.shared
        guard s.enableHandoverSound else { return }
        let vol = Float(s.duelVolume) / 100.0
        guard vol > 0.005 else { return }
        reloadAssets()
        guard let url = duelLaoWuURL else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.volume = min(1.0, max(0.0, vol))
            p.prepareToPlay()
            p.play()
            duelPlayer = p
            lastOwnAudioDeadline = max(lastOwnAudioDeadline, CACurrentMediaTime() + max(0.5, p.duration + 0.25))
        } catch {
            // Non-fatal if output audio device is unavailable
        }
    }

    func stopAll() {
        if duelPlayer?.isPlaying == true {
            duelPlayer?.stop()
        }
        duelPlayer = nil
    }

    private static func locateResource(name: String, ext: String) -> URL? {
        if let bundled = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "PetAudio") {
            return bundled
        }
        if let flat = Bundle.main.url(forResource: name, withExtension: ext) {
            return flat
        }
        let cwd = FileManager.default.currentDirectoryPath
        let devPath = (cwd as NSString).appendingPathComponent("Resources/PetAudio/\(name).\(ext)")
        if FileManager.default.fileExists(atPath: devPath) {
            return URL(fileURLWithPath: devPath)
        }
        let execDir = (Bundle.main.executablePath as NSString?)?.deletingLastPathComponent ?? ""
        if !execDir.isEmpty {
            let siblingRes = (execDir as NSString).appendingPathComponent("../Resources/PetAudio/\(name).\(ext)")
            if FileManager.default.fileExists(atPath: siblingRes) {
                return URL(fileURLWithPath: siblingRes)
            }
        }
        return nil
    }
}

// MARK: - Subtle Wireless Cloud-Dictation Aura Pill for KuroCat Mode

enum ShiftHandoverRenderer {
    static func drawCloudVoiceAura(in ctx: CGContext, physics: CatPhysics, skin: SkinSpec) {
        let headCenter = CatRenderer.headPosition(physics, skin: skin)
        let pulse = 0.5 + 0.5 * sin(physics.time * 6.4)
        let badgeCenter = CGPoint(x: headCenter.x + 42 * skin.shape.headScale, y: headCenter.y - 34 * skin.shape.headScale)

        ctx.saveGState()
        let pillRect = CGRect(x: badgeCenter.x - 16, y: badgeCenter.y - 10, width: 32, height: 20)
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.setShadow(offset: .zero, blur: 8, color: NSColor(calibratedRed: 0.38, green: 0.34, blue: 0.98, alpha: 0.55).cgColor)
        ctx.setFillColor(NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.18, alpha: 0.88).cgColor)
        ctx.addPath(pillPath)
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.52, green: 0.48, blue: 1.0, alpha: 0.72).cgColor)
        ctx.setLineWidth(1.1)
        ctx.addPath(pillPath)
        ctx.strokePath()

        let heights: [CGFloat] = [
            5.0 + 6.0 * abs(sin(physics.time * 9.5)),
            7.0 + 7.5 * pulse,
            4.5 + 6.5 * abs(cos(physics.time * 8.2))
        ]
        ctx.setFillColor(NSColor(calibratedRed: 0.78, green: 0.95, blue: 0.28, alpha: 0.96).cgColor)
        for i in 0..<3 {
            let bh = heights[i]
            let bx = badgeCenter.x - 7.5 + CGFloat(i) * 6.0
            let bar = CGRect(x: bx, y: badgeCenter.y - bh * 0.5, width: 3.0, height: bh)
            ctx.addPath(CGPath(roundedRect: bar, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            ctx.fillPath()
        }
        ctx.restoreGState()
    }
}
