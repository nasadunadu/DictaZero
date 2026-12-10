import SwiftUI
import AppKit

/// Native non-activating macOS desktop notification card that slides in at the top-right
/// whenever a registered user's quota application is approved or declined — even when the
/// main dashboard window is closed or TypeZero is running in the menu bar.
@MainActor
final class VipDecisionBannerController {
    static let shared = VipDecisionBannerController()

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(
        isApproved: Bool,
        title: String,
        message: String,
        actionLabel: String,
        colorScheme: ColorScheme? = nil,
        onAction: @escaping @MainActor () -> Void
    ) {
        // Never spawn UI windows during headless swift test runs.
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }

        dismissImmediately()

        let cardWidth: CGFloat = 356
        let cardHeight: CGFloat = 114
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let targetFrame = NSRect(
            x: visible.maxX - cardWidth - 18,
            y: visible.maxY - cardHeight - 16,
            width: cardWidth,
            height: cardHeight
        )
        let startFrame = NSRect(
            x: visible.maxX + 20,
            y: targetFrame.origin.y,
            width: cardWidth,
            height: cardHeight
        )

        let p = NSPanel(
            contentRect: startFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false

        let contentView = VipDecisionToastView(
            isApproved: isApproved,
            title: title,
            message: message,
            actionLabel: actionLabel,
            onAction: { [weak self] in
                self?.dismissAnimated()
                onAction()
            },
            onClose: { [weak self] in
                self?.dismissAnimated()
            }
        )
        .preferredColorScheme(colorScheme)

        let hosting = NSHostingView(rootView: contentView)
        hosting.frame = NSRect(origin: .zero, size: targetFrame.size)
        p.contentView = hosting
        p.alphaValue = 0
        p.orderFrontRegardless()
        self.panel = p

        if isApproved {
            NSSound(named: NSSound.Name("Glass"))?.play()
        } else {
            NSSound(named: NSSound.Name("Pop"))?.play()
        }

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrame(targetFrame, display: true)
            p.animator().alphaValue = 1.0
        }

        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            self?.dismissAnimated()
        }
    }

    func dismissAnimated() {
        dismissTask?.cancel()
        dismissTask = nil
        guard let p = panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            p.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                p.orderOut(nil)
            }
        })
    }

    private func dismissImmediately() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct VipDecisionToastView: View {
    let isApproved: Bool
    let title: String
    let message: String
    let actionLabel: String
    let onAction: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let isDark = (scheme == .dark)
        let accent = isApproved ? TZTheme.emerald : TZTheme.crimson

        HStack(alignment: .top, spacing: 11) {
            ZStack {
                Circle()
                    .fill(isApproved ? TZTheme.emeraldSoft : TZTheme.crimson.opacity(isDark ? 0.24 : 0.12))
                    .frame(width: 36, height: 36)
                Image(systemName: isApproved ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(TZTheme.inkMuted)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Spacer()
                    Button(actionLabel, action: onAction)
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 356, height: 114)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDark ? Color(red: 0.13, green: 0.14, blue: 0.17).opacity(0.96) : Color.white.opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(accent.opacity(isDark ? 0.45 : 0.35), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.42 : 0.14), radius: 14, x: 0, y: 6)
    }
}
