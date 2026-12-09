import SwiftUI
import AppKit

// MARK: - Minimal Interactive 4-Cat Preview Stage (24fps, pauses when hidden)

private final class PetMinimalPreviewNSView: NSView {
    let physics = CatPhysics()
    private var timer: Timer?
    private var lastTick: CFTimeInterval = CACurrentMediaTime()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            startTimerIfNeeded()
        } else {
            stopTimer()
        }
    }

    deinit {
        timer?.invalidate()
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            guard let self, self.window?.isVisible == true, !self.isHiddenOrHasHiddenAncestor else { return }
            let now = CACurrentMediaTime()
            let dt = min(0.05, max(0.008, CGFloat(now - self.lastTick)))
            self.lastTick = now
            self.physics.step(dt: dt, windowFrameInScreen: NSRect(x: 0, y: 0, width: 360, height: 320))
            self.needsDisplay = true
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let sx = bounds.width / CatPhysics.canvasSize.width
        let sy = bounds.height / CatPhysics.canvasSize.height
        let scale = min(sx, sy)
        let ox = (bounds.width - CatPhysics.canvasSize.width * scale) * 0.5
        let oy = (bounds.height - CatPhysics.canvasSize.height * scale) * 0.5

        ctx.saveGState()
        ctx.translateBy(x: ox, y: oy)
        ctx.scaleBy(x: scale, y: scale)
        CatRenderer.draw(in: ctx, physics: physics, showPermissionPill: false, isPreview: true)
        ctx.restoreGState()
    }
}

private struct PetMinimalPreviewStage: NSViewRepresentable {
    let coat: CatCoatTheme

    func makeNSView(context: Context) -> PetMinimalPreviewNSView {
        PetMinimalPreviewNSView(frame: .zero)
    }

    func updateNSView(_ nsView: PetMinimalPreviewNSView, context: Context) {
        nsView.needsDisplay = true
    }
}

// MARK: - Minimal Desktop Pet Settings View (4 Built-In Cats · Shift Handover · Toggle)

struct PetCompanionView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var pet: PetCompanionController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard
                catSelectorCard
                handoverAndBasicsCard
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(maxWidth: 880, alignment: .leading)
        }
        .scrollIndicators(.hidden)
    }

    private var headerCard: some View {
        HStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(TZTheme.recessedWell.opacity(0.65))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
                    )
                PetMinimalPreviewStage(coat: pet.coatTheme)
                    .padding(6)
            }
            .frame(width: 148, height: 128)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(L10n.t("pet.minimal.title"))
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(TZTheme.inkPrimary)

                    Text(pet.isEnabled ? L10n.t("pet.minimal.status.on") : L10n.t("pet.minimal.status.off"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pet.isEnabled ? TZTheme.emerald : TZTheme.inkMuted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((pet.isEnabled ? TZTheme.emerald : TZTheme.inkMuted).opacity(0.12))
                        .clipShape(Capsule())

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { pet.isEnabled },
                        set: { pet.setEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .labelsHidden()
                }

                Text(L10n.t("pet.minimal.subtitle"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if pet.isEnabled && pet.inputNeedsPermission {
                    Button {
                        pet.openInputMonitoringSettings()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "key.fill")
                                .font(.system(size: 11))
                            Text(L10n.t("pet.minimal.inputPermission"))
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(TZTheme.amber)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(TZTheme.amber.opacity(0.12))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .background(TZTheme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
        )
    }

    private var catSelectorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.t("pet.minimal.catsSection"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Spacer()
                Button {
                    pet.playShiftHandoverDemo()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.t("pet.minimal.demoHandover"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(TZTheme.accent)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(TZTheme.accentSoft)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(CatCoatTheme.allCases) { coat in
                    catCard(coat)
                }
            }
        }
        .padding(18)
        .background(TZTheme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
        )
        .opacity(pet.isEnabled ? 1.0 : 0.62)
    }

    private func catCard(_ coat: CatCoatTheme) -> some View {
        let isSelected = (pet.coatTheme == coat)
        let title = localizedCoatTitle(coat)
        let desc = localizedCoatSubtitle(coat)

        return Button {
            if !pet.isEnabled {
                pet.setEnabled(true)
            }
            pet.selectBuiltInCoat(coat)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(coatSwatchColor(coat))
                        .frame(width: 34, height: 34)
                        .overlay(
                            Circle().strokeBorder(Color.black.opacity(0.10), lineWidth: 1)
                        )
                    HStack(spacing: 4) {
                        Circle().fill(coatEyeColor(coat)).frame(width: 5.5, height: 5.5)
                        Circle().fill(coatEyeColor(coat)).frame(width: 5.5, height: 5.5)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(desc)
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(TZTheme.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(isSelected ? TZTheme.accentSoft.opacity(0.55) : TZTheme.recessedWell.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? TZTheme.accent.opacity(0.7) : TZTheme.cardBorder, lineWidth: isSelected ? 1.4 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var handoverAndBasicsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggleRow(
                title: L10n.t("pet.minimal.handoverAnim"),
                subtitle: L10n.t("pet.minimal.handoverAnim.desc"),
                isOn: Binding(get: { pet.enableHandoverAnimation }, set: { pet.setEnableHandoverAnimation($0) })
            )
            Divider().opacity(0.45).padding(.vertical, 10)
            toggleRow(
                title: L10n.t("pet.minimal.handoverSound"),
                subtitle: L10n.t("pet.minimal.handoverSound.desc"),
                isOn: Binding(get: { pet.enableHandoverSound }, set: { pet.setEnableHandoverSound($0) })
            )
            Divider().opacity(0.45).padding(.vertical, 10)
            toggleRow(
                title: L10n.t("pet.minimal.clickThrough"),
                subtitle: L10n.t("pet.minimal.clickThrough.desc"),
                isOn: Binding(get: { pet.fullClickThrough }, set: { pet.setFullClickThrough($0) })
            )
            Divider().opacity(0.45).padding(.vertical, 10)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.t("pet.minimal.resetPos"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("pet.minimal.resetPos.desc"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
                Spacer()
                Button(L10n.t("pet.minimal.resetPos.btn")) {
                    pet.resetPosition()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!pet.isEnabled)
            }
        }
        .padding(18)
        .background(TZTheme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
        )
        .opacity(pet.isEnabled ? 1.0 : 0.62)
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkSecondary)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    private func localizedCoatTitle(_ coat: CatCoatTheme) -> String {
        switch coat {
        case .classicBlack: return L10n.t("pet.cat.classicBlack")
        case .siamese:      return L10n.t("pet.cat.siamese")
        case .shorthair:    return L10n.t("pet.cat.shorthair")
        case .orangeWhite:  return L10n.t("pet.cat.orangeWhite")
        }
    }

    private func localizedCoatSubtitle(_ coat: CatCoatTheme) -> String {
        switch coat {
        case .classicBlack: return L10n.t("pet.cat.classicBlack.desc")
        case .siamese:      return L10n.t("pet.cat.siamese.desc")
        case .shorthair:    return L10n.t("pet.cat.shorthair.desc")
        case .orangeWhite:  return L10n.t("pet.cat.orangeWhite.desc")
        }
    }

    private func coatSwatchColor(_ coat: CatCoatTheme) -> Color {
        switch coat {
        case .classicBlack: return Color(red: 0.10, green: 0.10, blue: 0.12)
        case .siamese:      return Color(red: 0.34, green: 0.25, blue: 0.20)
        case .shorthair:    return Color(red: 0.66, green: 0.68, blue: 0.66)
        case .orangeWhite:  return Color(red: 0.85, green: 0.64, blue: 0.40)
        }
    }

    private func coatEyeColor(_ coat: CatCoatTheme) -> Color {
        switch coat {
        case .classicBlack: return Color(red: 0.79, green: 0.95, blue: 0.25)
        case .siamese:      return Color(red: 0.52, green: 0.82, blue: 0.96)
        case .shorthair:    return Color(red: 0.85, green: 0.70, blue: 0.34)
        case .orangeWhite:  return Color(red: 0.72, green: 0.75, blue: 0.45)
        }
    }
}
