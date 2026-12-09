import SwiftUI
import AppKit

@MainActor
final class TypeZeroAppDelegate: NSObject, NSApplicationDelegate {
    static var openMainWindowAction: (() -> Void)?
    private var activateWindowObserver: NSObjectProtocol?
    private var statusBarController: TZMenuBarPopoverController?

    func installStatusBarIfNeeded(appState: AppState) {
        guard statusBarController == nil else { return }
        statusBarController = TZMenuBarPopoverController(appState: appState)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        activateWindowObserver = DistributedNotificationCenter.default().addObserver(
            forName: .typeZeroActivateMainWindow,
            object: Bundle.main.bundleIdentifier ?? AppLaunchGuard.expectedBundleID,
            queue: .main
        ) { _ in
            Task { @MainActor in
                Self.openMainWindowAction?()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusBarController?.teardown()
        statusBarController = nil
        if let obs = activateWindowObserver {
            DistributedNotificationCenter.default().removeObserver(obs)
            activateWindowObserver = nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.openMainWindowAction?()
        return true
    }
}

public struct TypeZeroApp: App {
    @NSApplicationDelegateAdaptor(TypeZeroAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    public init() {}

    public var body: some Scene {
        Window(L10n.t("brand.name"), id: "main") {
            MainWindowHost(appState: appState, appDelegate: appDelegate)
                .navigationTitle(L10n.t("brand.name"))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1120, height: 760)
        .defaultPosition(.center)
    }
}

private struct MainWindowHost: View {
    @ObservedObject var appState: AppState
    let appDelegate: TypeZeroAppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MainDashboardView(appState: appState)
            .background(TZWindowChromeConfigurator())
            .onAppear {
                TypeZeroAppDelegate.openMainWindowAction = {
                    TZWindowPlacement.bringMainWindowToFront {
                        openWindow(id: "main")
                    }
                }
                appDelegate.installStatusBarIfNeeded(appState: appState)
            }
    }
}

// MARK: - Native NSStatusItem + Borderless Transparent NSPanel Controller
// Completely bypasses macOS MenuBarExtra(.window) NSMenu chrome white bars & square-corner fallback.

private final class MenuBarKeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class TZMenuBarPopoverController: NSObject {
    private let appState: AppState
    private let statusItem: NSStatusItem
    private var panel: MenuBarKeyablePanel?
    private var hostingView: NSHostingView<TypeZeroMenuBarPopover>?
    nonisolated(unsafe) private var globalMouseMonitor: Any?
    nonisolated(unsafe) private var localMouseMonitor: Any?
    nonisolated(unsafe) private var localKeyMonitor: Any?
    nonisolated(unsafe) private var spaceObserver: NSObjectProtocol?
    private var isOpen = false

    init(appState: AppState) {
        self.appState = appState
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        configureStatusButton()
    }

    deinit {
        if let mon = globalMouseMonitor { NSEvent.removeMonitor(mon) }
        if let mon = localMouseMonitor { NSEvent.removeMonitor(mon) }
        if let mon = localKeyMonitor { NSEvent.removeMonitor(mon) }
        if let obs = spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        if let symbol = NSImage(systemSymbolName: "infinity", accessibilityDescription: L10n.t("brand.name"))?
            .withSymbolConfiguration(config) {
            symbol.isTemplate = true
            button.image = symbol
            button.imagePosition = .imageOnly
        } else {
            button.title = "∞"
        }
        button.toolTip = L10n.t("brand.name")
        button.target = self
        button.action = #selector(handleStatusButtonClick(_:))
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    @objc private func handleStatusButtonClick(_ sender: AnyObject?) {
        if isOpen {
            closePopover()
        } else {
            openPopover()
        }
    }

    func openPopover() {
        guard !isOpen else { return }
        let panel = ensurePanel()
        applyAppearance(to: panel)
        updatePanelFrame(panel)

        isOpen = true
        statusItem.button?.highlight(true)

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        installDismissMonitors()
    }

    func closePopover() {
        guard isOpen else { return }
        isOpen = false
        removeDismissMonitors()
        statusItem.button?.highlight(false)
        panel?.orderOut(nil)
    }

    func teardown() {
        closePopover()
        panel?.close()
        panel = nil
        hostingView = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func ensurePanel() -> MenuBarKeyablePanel {
        if let existing = panel {
            return existing
        }
        let created = MenuBarKeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: TypeZeroMenuBarPopover.panelWidth, height: 460),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = false
        created.level = .statusBar
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        created.hidesOnDeactivate = false
        created.isMovable = false
        created.isReleasedWhenClosed = false

        let rootView = TypeZeroMenuBarPopover(
            appState: appState,
            onDismiss: { [weak self] in
                self?.closePopover()
            },
            onOpenMainWindow: {
                TypeZeroAppDelegate.openMainWindowAction?()
            },
            onContentSizeChange: { [weak self] in
                guard let self, self.isOpen, let activePanel = self.panel else { return }
                self.updatePanelFrame(activePanel)
            }
        )
        let host = NSHostingView(rootView: rootView)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        created.contentView = host

        self.hostingView = host
        self.panel = created
        return created
    }

    private func applyAppearance(to panel: NSPanel) {
        switch appState.llmConfig.appearance {
        case .system:
            panel.appearance = nil
        case .light:
            panel.appearance = NSAppearance(named: .aqua)
        case .dark:
            panel.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func updatePanelFrame(_ panel: NSPanel) {
        guard let host = hostingView else { return }
        host.layoutSubtreeIfNeeded()
        let fitted = host.fittingSize
        let panelSize = NSSize(
            width: max(fitted.width, TypeZeroMenuBarPopover.panelWidth),
            height: max(fitted.height, 260)
        )

        guard let button = statusItem.button, let buttonWindow = button.window else {
            panel.setContentSize(panelSize)
            return
        }
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonScreenRect = buttonWindow.convertToScreen(buttonRectInWindow)

        let screen = buttonWindow.screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(buttonScreenRect) })
            ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let cardTopGap: CGFloat = 6
        let desiredOriginX = round(buttonScreenRect.midX - panelSize.width / 2)
        let minX = visibleFrame.minX + 8 - TypeZeroMenuBarPopover.shadowPadH
        let maxX = visibleFrame.maxX - 8 + TypeZeroMenuBarPopover.shadowPadH - panelSize.width
        let clampedX = min(max(desiredOriginX, minX), max(minX, maxX))

        let desiredTopY = round(buttonScreenRect.minY - cardTopGap + TypeZeroMenuBarPopover.shadowPadTop)
        let desiredOriginY = max(visibleFrame.minY + 4, desiredTopY - panelSize.height)

        panel.setFrame(
            NSRect(x: clampedX, y: desiredOriginY, width: panelSize.width, height: panelSize.height),
            display: true
        )
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover()
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.isOpen else { return event }
            let targetWindow = event.window
            if targetWindow === self.panel, let activePanel = self.panel {
                let cardRect = NSRect(
                    x: TypeZeroMenuBarPopover.shadowPadH,
                    y: TypeZeroMenuBarPopover.shadowPadBottom,
                    width: TypeZeroMenuBarPopover.cardWidth,
                    height: max(0, activePanel.frame.height - TypeZeroMenuBarPopover.shadowPadTop - TypeZeroMenuBarPopover.shadowPadBottom)
                )
                if !cardRect.contains(event.locationInWindow) {
                    self.closePopover()
                    return nil
                }
                return event
            }
            if targetWindow === self.statusItem.button?.window {
                return event
            }
            // Keep popover open while interacting with SwiftUI Menu dropdowns hosted at popup-menu level
            if let win = targetWindow, win.level.rawValue >= NSWindow.Level.popUpMenu.rawValue {
                return event
            }
            self.closePopover()
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isOpen else { return event }
            if event.keyCode == 53 { // Escape
                self.closePopover()
                return nil
            }
            if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
               event.charactersIgnoringModifiers?.lowercased() == "q" {
                NSApplication.shared.terminate(nil)
                return nil
            }
            return event
        }

        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.closePopover()
            }
        }
    }

    private func removeDismissMonitors() {
        if let mon = globalMouseMonitor {
            NSEvent.removeMonitor(mon)
            globalMouseMonitor = nil
        }
        if let mon = localMouseMonitor {
            NSEvent.removeMonitor(mon)
            localMouseMonitor = nil
        }
        if let mon = localKeyMonitor {
            NSEvent.removeMonitor(mon)
            localKeyMonitor = nil
        }
        if let obs = spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            spaceObserver = nil
        }
    }
}

// MARK: - Studio Glass Menu Bar Popover Card (100% Custom Rounded NSPanel Surface)

struct TypeZeroMenuBarPopover: View {
    static let cardWidth: CGFloat = 312
    static let cardCornerRadius: CGFloat = 16
    static let shadowPadH: CGFloat = 20
    static let shadowPadTop: CGFloat = 10
    static let shadowPadBottom: CGFloat = 24
    static var panelWidth: CGFloat { cardWidth + shadowPadH * 2 }

    @ObservedObject var appState: AppState
    var onDismiss: () -> Void = {}
    var onOpenMainWindow: () -> Void = {}
    var onContentSizeChange: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredAction: String? = nil

    var body: some View {
        let ready = appState.accessibilityGranted && appState.micAuthorized
        let isDark = (scheme == .dark)

        VStack(alignment: .leading, spacing: 11) {
            // 1. Identity & Live Status Header
            HStack(spacing: 10) {
                TZBrandEmblemView(size: 34, language: appState.resolvedAppLanguage)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(L10n.t("brand.name"))
                            .font(TZFont.brand(15.5))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .lineLimit(1)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(ready ? TZTheme.emerald : TZTheme.amber)
                                .frame(width: 6, height: 6)
                            Text(ready ? L10n.t("status.ready") : L10n.t("status.needsPermission"))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(ready ? TZTheme.emerald : TZTheme.amber)
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(ready ? TZTheme.emeraldSoft : TZTheme.amberSoft)
                        .clipShape(Capsule())
                    }
                    HStack(spacing: 4) {
                        Text(L10n.t("menubar.pressPrefix"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(TZTheme.inkMuted)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(appState.activeTriggerCompactLabel)
                            .font(TZFont.mono(10, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(TZTheme.cardBg)
                            .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                    .strokeBorder(TZTheme.cardBorder, lineWidth: 0.7)
                            )
                        Text(L10n.f("menubar.speakAnytime", activeEngineShortText))
                            .font(.system(size: 10.5))
                            .foregroundStyle(TZTheme.inkMuted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }

            // 2. Compact Today & Total Telemetry Strip
            HStack(spacing: 8) {
                statMiniTile(label: L10n.t("menubar.stat.today"), value: formatNum(appState.todayCharactersDictated), unit: L10n.t("unit.chars"))
                statMiniTile(label: L10n.t("menubar.stat.total"), value: formatNum(appState.totalCharactersDictated), unit: L10n.t("unit.chars"))
            }

            if let upd = appState.availableUpdate {
                Button {
                    presentMainWindow(tab: .settings, settingsTab: .account)
                    Task { await appState.installAvailableUpdate() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11.5))
                        Text(L10n.f("menubar.updateAvailable", upd.tag))
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .foregroundStyle(TZTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(TZTheme.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // 3. Unmistakable Primary Action Button: Open Main Window
            let openHovered = (hoveredAction == "open")
            Button {
                presentMainWindow(tab: .home)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "macwindow")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(L10n.t("menubar.openMainWindow"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.82))
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(
                    ZStack {
                        RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: openHovered
                                        ? [Color(red: 0.41, green: 0.36, blue: 0.99), Color(red: 0.28, green: 0.23, blue: 0.90)]
                                        : [Color(red: 0.36, green: 0.31, blue: 0.96), Color(red: 0.24, green: 0.20, blue: 0.85)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.24), Color.clear],
                                    startPoint: .top,
                                    endPoint: .center
                                )
                            )
                            .padding(0.8)
                    }
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.9
                        )
                )
                .shadow(
                    color: Color(red: 0.28, green: 0.22, blue: 0.90).opacity(openHovered ? 0.42 : 0.28),
                    radius: openHovered ? 8 : 5.5,
                    x: 0,
                    y: 2.5
                )
                .contentShape(RoundedRectangle(cornerRadius: 10.5, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { inside in
                hoveredAction = inside ? "open" : (hoveredAction == "open" ? nil : hoveredAction)
            }

            // 4. Crisp 3-Column Quick-Jump Dock (History / Dictionary / Settings)
            HStack(spacing: 7) {
                quickJumpTile(
                    id: "history",
                    icon: "clock.fill",
                    tint: TZTheme.accent,
                    tintSoft: TZTheme.accentSoft,
                    title: L10n.t("menubar.quick.history"),
                    subtitle: L10n.f("menubar.quick.historyCount", appState.history.count)
                ) {
                    presentMainWindow(tab: .history)
                }
                quickJumpTile(
                    id: "dict",
                    icon: "book.closed.fill",
                    tint: TZTheme.emerald,
                    tintSoft: TZTheme.emeraldSoft,
                    title: L10n.t("menubar.quick.dictionary"),
                    subtitle: L10n.f("menubar.quick.dictionaryCount", appState.lexiconStore.entries.count)
                ) {
                    presentMainWindow(tab: .dictionary)
                }
                quickJumpTile(
                    id: "settings",
                    icon: "gearshape.fill",
                    tint: TZTheme.cyan,
                    tintSoft: TZTheme.cyanSoft,
                    title: L10n.t("menubar.quick.settings"),
                    subtitle: "⌘,"
                ) {
                    presentMainWindow(tab: .settings)
                }
            }

            // 4b. Compact Translation & Multi-Mic Quick Switcher (strictly hidden when unused / single mic)
            if appState.llmConfig.enableTranslationHotkey || appState.shouldShowMicDevicePicker {
                VStack(spacing: 0) {
                    if appState.llmConfig.enableTranslationHotkey {
                        HStack(spacing: 6) {
                            Image(systemName: "globe")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(TZTheme.cyan)
                                .frame(width: 16)
                            Text(L10n.t("menubar.translate"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(TZTheme.inkPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(compactTranslateHotkeyLabel)
                                .font(TZFont.mono(9.5, weight: .semibold))
                                .foregroundStyle(TZTheme.inkSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(TZTheme.recessedWell)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                            Spacer(minLength: 4)

                            Menu(appState.translationSourceOption.shortBadge) {
                                ForEach(TranslationSourceOption.allOptions) { srcOpt in
                                    Button(srcOpt.displayName) { appState.setTranslationSource(srcOpt) }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(TZTheme.cardElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.7))
                            .fixedSize()

                            Button {
                                appState.swapTranslationLanguages()
                            } label: {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(TZTheme.accent)
                            }
                            .buttonStyle(.plain)

                            Menu(appState.llmConfig.translationTargetLanguage.shortBadge) {
                                ForEach(TranslationLanguage.allCases) { targetOpt in
                                    Button(targetOpt.displayName) { appState.setTranslationTarget(targetOpt) }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3)
                            .background(TZTheme.cardElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.7))
                            .fixedSize()
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                    }

                    if appState.llmConfig.enableTranslationHotkey && appState.shouldShowMicDevicePicker {
                        TZHairline(leadingInset: 38)
                    }

                    if appState.shouldShowMicDevicePicker {
                        HStack(spacing: 8) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(TZTheme.accent)
                                .frame(width: 18)
                            Text(L10n.t("menubar.microphone"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(TZTheme.inkPrimary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Circle()
                                .fill(appState.resolvedMicRoute.isPreferredDisconnected ? TZTheme.amber : Color(red: 0.07, green: 0.80, blue: 0.44))
                                .frame(width: 6.5, height: 6.5)
                            Spacer(minLength: 4)
                            Menu(appState.llmConfig.preferredMicDeviceUID == "auto" ? "\(L10n.t("common.auto")) · \(appState.activeResolvedMicName)" : appState.activeResolvedMicName) {
                                Button(L10n.t("menubar.micAutoRecommended")) { appState.selectMicDevice(uid: "auto", name: "") }
                                ForEach(AudioInputDeviceCategory.allCases, id: \.rawValue) { cat in
                                    let catDevs = appState.availableInputDevices.filter { $0.category == cat }
                                    if !catDevs.isEmpty {
                                        Section(cat.sectionTitle) {
                                            ForEach(catDevs) { dev in
                                                Button(dev.name) { appState.selectMicDevice(uid: dev.uid, name: dev.name) }
                                            }
                                        }
                                    }
                                }
                            }
                            .menuStyle(.borderlessButton)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(TZTheme.inkPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .frame(maxWidth: 156, alignment: .trailing)
                            .background(TZTheme.cardElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.7))
                            .fixedSize()
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                    }
                }
                .background(TZTheme.cardBg)
                .clipShape(RoundedRectangle(cornerRadius: 10.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                        .strokeBorder(TZTheme.cardBorder, lineWidth: 0.9)
                )
            }

            // 5. Grouped Quick Toggles Card
            VStack(spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: "dock.rectangle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .frame(width: 18)
                    Text(L10n.t("menubar.showInDock"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Spacer()
                    Toggle("", isOn: $appState.llmConfig.showInDock)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(TZTheme.accent)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8.5)

                TZHairline(leadingInset: 38)

                HStack(spacing: 9) {
                    Image(systemName: "speaker.slash")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .frame(width: 18)
                    Text(L10n.t("menubar.autoMute"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Spacer()
                    Toggle("", isOn: $appState.llmConfig.enableAutoMuteDuringDictation)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .tint(TZTheme.accent)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8.5)
            }
            .background(TZTheme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 10.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                    .strokeBorder(TZTheme.cardBorder, lineWidth: 0.9)
            )

            // 6. Clean Compact Footer (Update + Quit)
            HStack(spacing: 8) {
                let updateHovered = (hoveredAction == "update")
                Button {
                    presentMainWindow(tab: .settings, settingsTab: .account)
                    Task { await appState.checkForUpdates(manual: true) }
                } label: {
                    HStack(spacing: 5.5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(updateHovered ? TZTheme.accent : TZTheme.inkSecondary)
                        Text(appState.isCheckingForUpdate ? L10n.t("update.checking") : L10n.t("update.check"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.inkSecondary)
                        Text("v\(appState.currentAppVersion)")
                            .font(TZFont.mono(10))
                            .foregroundStyle(TZTheme.inkMuted)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(updateHovered ? TZTheme.hoverFill : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(appState.isCheckingForUpdate || appState.isInstallingUpdate)
                .onHover { inside in
                    hoveredAction = inside ? "update" : (hoveredAction == "update" ? nil : hoveredAction)
                }

                Spacer()

                let quitHovered = (hoveredAction == "quit")
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    HStack(spacing: 4.5) {
                        Image(systemName: "power")
                            .font(.system(size: 11, weight: .semibold))
                        Text(L10n.t("menubar.quit"))
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("⌘Q")
                            .font(TZFont.mono(9.5))
                            .opacity(0.75)
                    }
                    .foregroundStyle(quitHovered ? TZTheme.crimson : TZTheme.crimson.opacity(isDark ? 0.90 : 0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(quitHovered ? TZTheme.crimsonSoft : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    hoveredAction = inside ? "quit" : (hoveredAction == "quit" ? nil : hoveredAction)
                }
            }
        }
        .padding(14)
        .frame(width: Self.cardWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            TZCanvasBackdrop()
                .clipShape(RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous))
        )
        .clipShape(RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [Color.white.opacity(0.20), Color.white.opacity(0.08)]
                            : [Color.white.opacity(0.88), Color(red: 0.28, green: 0.27, blue: 0.48).opacity(0.16)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
        )
        .shadow(
            color: Color.black.opacity(isDark ? 0.50 : 0.16),
            radius: 14,
            x: 0,
            y: 7
        )
        .shadow(
            color: Color.black.opacity(isDark ? 0.24 : 0.06),
            radius: 2.5,
            x: 0,
            y: 1
        )
        .padding(.top, Self.shadowPadTop)
        .padding(.bottom, Self.shadowPadBottom)
        .padding(.horizontal, Self.shadowPadH)
        .background(Color.clear)
        .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
        .onChange(of: appState.availableUpdate?.tag) { _, _ in
            DispatchQueue.main.async { onContentSizeChange() }
        }
        .onChange(of: appState.llmConfig.enableTranslationHotkey) { _, _ in
            DispatchQueue.main.async { onContentSizeChange() }
        }
        .onChange(of: appState.shouldShowMicDevicePicker) { _, _ in
            DispatchQueue.main.async { onContentSizeChange() }
        }
    }

    private func quickJumpTile(
        id: String,
        icon: String,
        tint: Color,
        tintSoft: Color,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        let hovered = (hoveredAction == id)
        return Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(tintSoft)
                        .frame(width: 26, height: 26)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                }
                VStack(spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(TZFont.mono(9.5))
                        .foregroundStyle(TZTheme.inkMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(hovered ? TZTheme.cardElevated : TZTheme.cardBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(hovered ? tint.opacity(0.42) : TZTheme.cardBorder, lineWidth: hovered ? 1.0 : 0.9)
            )
            .shadow(
                color: hovered ? tint.opacity(0.14) : Color.black.opacity(0.03),
                radius: hovered ? 5 : 2,
                x: 0,
                y: hovered ? 2 : 1
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredAction = inside ? id : (hoveredAction == id ? nil : hoveredAction)
        }
    }

    private var compactTranslateHotkeyLabel: String {
        switch appState.translateTriggerKey {
        case .fnKey: return "Fn"
        case .leftOption: return L10n.t("hotkey.compact.leftOption")
        case .rightOption: return L10n.t("hotkey.compact.rightOption")
        case .leftCommand: return L10n.t("hotkey.compact.leftCommand")
        case .rightCommand: return L10n.t("hotkey.compact.rightCommand")
        case .leftControl: return L10n.t("hotkey.compact.leftControl")
        case .rightControl: return L10n.t("hotkey.compact.rightControl")
        case .leftShift: return L10n.t("hotkey.compact.leftShift")
        case .rightShift: return L10n.t("hotkey.compact.rightShift")
        case .optionSpace: return "⌥Space"
        case .custom: return appState.translateCustomHotkey.label
        }
    }

    private var activeEngineShortText: String {
        if appState.isOfficialCloudTrialActive { return L10n.t("menubar.engine.official") }
        switch appState.llmConfig.asrProvider {
        case .volcSeedASR: return L10n.t("asr.volcSeedASR.pill")
        case .openAIWhisper: return appState.isGroqASRSelected ? "Groq" : "OpenAI"
        case .localSenseVoice: return L10n.t("sidebar.badge.offline")
        }
    }

    private func statMiniTile(label: String, value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundStyle(TZTheme.inkMuted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(TZFont.metric(19))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(unit)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(TZTheme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.9))
    }

    private func formatNum(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    @MainActor
    private func presentMainWindow(tab: SidebarTab?, settingsTab: SettingsSectionTab? = nil) {
        if let tab { appState.selectedTab = tab }
        if let settingsTab { appState.selectedSettingsTab = settingsTab }
        onDismiss()
        onOpenMainWindow()
    }
}
