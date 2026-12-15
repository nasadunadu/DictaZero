import SwiftUI
import AppKit

// MARK: - Settings View (General, Shortcuts, Appearance & Account)

struct SettingsView: View {
    @ObservedObject var appState: AppState
    var previewMicDevicesOverride: [AudioInputDevice]? = nil
    var previewIsMicTestingOverride: Bool? = nil
    var previewMicTestLevelOverride: Float? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var showResetTCCConfirm: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 13) {
                Text(L10n.t("sidebar.settings"))
                    .font(TZFont.title(24))
                    .foregroundStyle(TZTheme.inkPrimary)

                TZSegmentedBar(
                    items: SettingsSectionTab.allCases.map { tab in
                        TZSegmentedBar.Item(
                            title: tab.title,
                            icon: tab.icon,
                            isSelected: appState.selectedSettingsTab == tab
                        ) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                appState.selectedSettingsTab = tab
                            }
                        }
                    }
                )
            }

            switch appState.selectedSettingsTab {
            case .general:
                generalTabContent
            case .account:
                accountTabContent
            }
        }
        .onDisappear {
            if appState.recordingShortcutTarget != nil {
                appState.cancelShortcutCapture()
            }
            appState.stopMicTest()
        }
    }

    // MARK: - Tab 1: 通用与快捷键

    private var effectiveMicDevices: [AudioInputDevice] {
        previewMicDevicesOverride ?? appState.availableInputDevices
    }

    private var effectiveMicRoute: MicRouteResolution {
        if let overrideDevs = previewMicDevicesOverride {
            return AudioInputDeviceManager.resolveEffectiveInputDevice(
                preferredUID: appState.llmConfig.preferredMicDeviceUID,
                devices: overrideDevs,
                defaultDeviceID: overrideDevs.first(where: { $0.isSystemDefault })?.deviceID ?? overrideDevs.first?.deviceID,
                isClamshellClosed: false
            )
        }
        return appState.resolvedMicRoute
    }

    private var effectiveShouldShowMicPicker: Bool {
        AudioInputDeviceManager.shouldShowMicDevicePicker(
            availableCount: effectiveMicDevices.count,
            hasDisconnectedPreferredDevice: effectiveMicRoute.isPreferredDisconnected
        )
    }

    private var effectiveIsMicTesting: Bool {
        previewIsMicTestingOverride ?? appState.isMicTesting
    }

    private var effectiveMicTestLevel: Float {
        previewMicTestLevelOverride ?? appState.micTestLevel
    }

    private var generalTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            TZGroupedSection(title: L10n.t("settings.section.hotkeys")) {
                // Row 1: Primary Dictation Hotkey
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.t("settings.hotkey.dictateTitle"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        Text(L10n.t("settings.hotkey.dictateSubtitle"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkMuted)
                    }

                    Spacer()

                    if appState.isRecordingShortcut {
                        HStack(spacing: 7) {
                            Text(L10n.t("settings.hotkey.pressAny"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                                .background(Capsule().fill(TZTheme.accent))
                            Button(L10n.t("common.cancel")) { appState.cancelShortcutCapture() }
                                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                        }
                    } else {
                        TZKeycapView(label: appState.activeTriggerCompactLabel, size: .medium, highlighted: true)

                        Menu(L10n.t("settings.hotkey.presets")) {
                            ForEach(TriggerKeyOption.presetMatrixOrder) { opt in
                                Button {
                                    appState.setDictateTriggerKey(opt)
                                } label: {
                                    HStack {
                                        Text(opt.displayName)
                                        if appState.triggerKey == opt {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(TZTheme.cardElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 1))
                        .fixedSize()

                        Button {
                            appState.startShortcutCapture(for: .dictate)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "record.circle")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(TZTheme.accent)
                                Text(L10n.t("settings.hotkey.record"))
                            }
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                TZHairline(leadingInset: 16)

                settingsControlRow(title: L10n.t("settings.trigger.title"), subtitle: L10n.t("settings.trigger.subtitle")) {
                    TZSegmentedBar(
                        items: [
                            .init(title: L10n.t("settings.trigger.tap"), isSelected: appState.triggerBehavior == .tapToggle) {
                                appState.triggerBehavior = .tapToggle
                            },
                            .init(title: L10n.t("settings.trigger.hold"), isSelected: appState.triggerBehavior == .holdToTalk) {
                                appState.triggerBehavior = .holdToTalk
                            }
                        ],
                        compact: true
                    )
                    .frame(width: 210)
                }

                TZHairline(leadingInset: 16)

                settingsControlRow(title: L10n.t("settings.output.title"), subtitle: L10n.t("settings.output.subtitle")) {
                    TZSegmentedBar(
                        items: [
                            .init(title: L10n.t("settings.output.streaming"), isSelected: appState.llmConfig.enableLiveInlineTyping) {
                                appState.llmConfig.enableLiveInlineTyping = true
                            },
                            .init(title: L10n.t("settings.output.instantPaste"), isSelected: !appState.llmConfig.enableLiveInlineTyping) {
                                appState.llmConfig.enableLiveInlineTyping = false
                            }
                        ],
                        compact: true
                    )
                    .frame(width: 210)
                }
            }

            microphoneInputSection

            // Appearance & Floating HUD Pickers (Refined Apple System Settings Grade Thumbnails!)
            TZGroupedSection(title: L10n.t("settings.section.appearance")) {
                VStack(alignment: .leading, spacing: 15) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(L10n.t("settings.appearance.theme"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        HStack(spacing: 11) {
                            ForEach(AppAppearanceOption.allCases) { opt in
                                appearancePreviewCard(opt)
                            }
                        }
                    }

                    TZHairline()

                    VStack(alignment: .leading, spacing: 9) {
                        Text(L10n.t("settings.appearance.pill"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        HStack(spacing: 11) {
                            ForEach(FloatingPillStyleOption.allCases) { styleOpt in
                                pillStylePreviewCard(styleOpt)
                            }
                        }
                    }
                }
                .padding(16)
            }

            // Smart Switches
            TZGroupedSection(title: L10n.t("settings.section.smart")) {
                settingsSwitchRow(icon: "pause.circle.fill", tint: TZTheme.accent, title: L10n.t("settings.switch.autoMute.title"), subtitle: L10n.t("settings.switch.autoMute.subtitle"), isOn: $appState.llmConfig.enableAutoMuteDuringDictation)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "hare.fill", tint: TZTheme.emerald, title: L10n.t("settings.switch.fastBypass.title"), subtitle: L10n.t("settings.switch.fastBypass.subtitle"), isOn: $appState.llmConfig.enableFastBypassForShortPhrases)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "waveform.and.mic", tint: TZTheme.cyan, title: L10n.t("settings.switch.whisperAGC.title"), subtitle: L10n.t("settings.switch.whisperAGC.subtitle"), isOn: $appState.llmConfig.enableWhisperAGC)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "bolt.horizontal.circle.fill", tint: TZTheme.emerald, title: L10n.t("settings.switch.instantMic.title"), subtitle: L10n.t("settings.switch.instantMic.subtitle"), isOn: $appState.llmConfig.enableInstantMicWarmStandby)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "textformat.abc", tint: TZTheme.accent, title: L10n.t("settings.switch.pangu.title"), subtitle: L10n.t("settings.switch.pangu.subtitle"), isOn: $appState.llmConfig.enablePanguSpacing)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(
                    icon: "brain.head.profile",
                    tint: TZTheme.amber,
                    title: L10n.t("settings.switch.autoLearn.title"),
                    subtitle: L10n.t("settings.switch.autoLearn.subtitle"),
                    isOn: Binding(
                        get: { appState.llmConfig.enableAutoLearn },
                        set: { newValue in
                            var updated = appState.llmConfig
                            updated.enableAutoLearn = newValue
                            updated.personalization.enableHabitLearning = newValue
                            appState.llmConfig = updated
                        }
                    )
                )
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "bubble.left.fill", tint: TZTheme.cyan, title: L10n.t("settings.switch.stripPeriod.title"), subtitle: L10n.t("settings.switch.stripPeriod.subtitle"), isOn: $appState.llmConfig.stripTrailingPeriodInChatApps)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "dock.rectangle", tint: TZTheme.inkSecondary, title: L10n.t("settings.switch.showInDock.title"), subtitle: L10n.t("settings.switch.showInDock.subtitle"), isOn: $appState.llmConfig.showInDock)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "waveform.path.ecg", tint: TZTheme.emerald, title: L10n.t("settings.switch.diagnostics.title"), subtitle: L10n.t("settings.switch.diagnostics.subtitle"), isOn: $appState.llmConfig.enableDiagnosticTelemetry)
            }

            // Permissions & Maintenance
            TZGroupedSection(title: L10n.t("settings.section.permissions")) {
                HStack(spacing: 8) {
                    TZPermissionPill(title: L10n.t("menubar.microphone"), ok: appState.micAuthorized)
                    TZPermissionPill(title: L10n.t("settings.perm.accessibility"), ok: appState.accessibilityGranted)
                    Spacer()
                    Button(L10n.t("settings.perm.request")) { appState.requestAllPermissions() }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                    Button(L10n.t("settings.perm.resetTCC")) { showResetTCCConfirm = true }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                        .alert(L10n.t("settings.perm.resetConfirmTitle"), isPresented: $showResetTCCConfirm) {
                            Button(L10n.t("common.cancel"), role: .cancel) {}
                            Button(L10n.t("settings.perm.resetConfirmAction"), role: .destructive) {
                                appState.resetStaleTCCAndOpenSettings()
                            }
                        } message: {
                            Text(L10n.t("settings.perm.resetConfirmMessage"))
                        }
                    Button(L10n.t("settings.perm.onboarding")) { appState.showOnboardingSheet = true }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - 麦克风与音频输入

    @ViewBuilder
    private var microphoneInputSection: some View {
        let route = effectiveMicRoute
        let activeName = route.effectiveDevice?.name ?? L10n.t("settings.mic.systemDefault")
        let rateSuffix = route.effectiveDevice?.sampleRateLabel ?? ""
        let isDisconnected = route.isPreferredDisconnected
        let showPicker = effectiveShouldShowMicPicker
        let dotColor = isDisconnected ? TZTheme.amber : Color(red: 0.07, green: 0.80, blue: 0.44)
        let savedName = appState.llmConfig.preferredMicDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)

        let subtitleText: String = {
            if isDisconnected {
                let offlineLabel = savedName.isEmpty ? L10n.t("settings.mic.externalDevice") : savedName
                return L10n.f("settings.mic.disconnectedFallback", offlineLabel, activeName)
            }
            if !showPicker {
                return rateSuffix.isEmpty ? L10n.f("settings.mic.using", activeName) : L10n.f("settings.mic.usingWithRate", activeName, rateSuffix)
            }
            if route.reason == .bluetoothA2DPBypass {
                return L10n.f("settings.mic.usingBluetoothSafe", activeName)
            }
            return rateSuffix.isEmpty ? L10n.f("settings.mic.using", activeName) : L10n.f("settings.mic.usingWithRate", activeName, rateSuffix)
        }()

        TZGroupedSection(title: L10n.t("settings.mic.sectionTitle")) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("settings.mic.inputDevice"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)

                        HStack(spacing: 6) {
                            ZStack {
                                Circle()
                                    .fill(dotColor.opacity(0.24))
                                    .frame(width: 14, height: 14)
                                Circle()
                                    .fill(dotColor)
                                    .frame(width: 8, height: 8)
                            }
                            Text(subtitleText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(isDisconnected ? TZTheme.amber : TZTheme.inkMuted)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    if showPicker {
                        HStack(spacing: 5) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(TZTheme.accent)
                            Picker("", selection: Binding(
                                get: { appState.llmConfig.preferredMicDeviceUID },
                                set: { newUID in
                                    if newUID == "auto" {
                                        appState.selectMicDevice(uid: "auto", name: "")
                                    } else if let dev = effectiveMicDevices.first(where: { $0.uid == newUID }) {
                                        appState.selectMicDevice(uid: dev.uid, name: dev.name)
                                    }
                                }
                            )) {
                                Text(L10n.t("menubar.micAutoRecommended")).tag("auto")
                                if isDisconnected {
                                    let offlineLabel = savedName.isEmpty ? L10n.t("settings.mic.selectedDevice") : savedName
                                    Text(L10n.f("settings.mic.offlineTag", offlineLabel)).tag(appState.llmConfig.preferredMicDeviceUID)
                                }
                                ForEach(AudioInputDeviceCategory.allCases, id: \.rawValue) { cat in
                                    let catDevices = effectiveMicDevices.filter { $0.category == cat }
                                    if !catDevices.isEmpty {
                                        Section(cat.sectionTitle) {
                                            ForEach(catDevices) { dev in
                                                Text(dev.isBluetooth ? L10n.f("settings.mic.bluetoothHFP", dev.name) : dev.name).tag(dev.uid)
                                            }
                                        }
                                    }
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(TZTheme.cardElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(TZTheme.accent.opacity(0.28), lineWidth: 1)
                        )
                    } else {
                        HStack(spacing: 6) {
                            Image(systemName: "mic.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color(red: 0.07, green: 0.80, blue: 0.44))
                            Text(activeName)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(TZTheme.inkPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(TZTheme.recessedWell.opacity(0.75))
                        .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                .strokeBorder(TZTheme.hairline, lineWidth: 0.9)
                        )
                    }

                    Button {
                        appState.toggleMicTest()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: effectiveIsMicTesting ? "stop.circle.fill" : "waveform")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(effectiveIsMicTesting ? TZTheme.accent : TZTheme.inkSecondary)
                            Text(effectiveIsMicTesting ? L10n.t("settings.mic.stopTest") : L10n.t("settings.mic.test"))
                        }
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                }

                if route.reason == .explicitUserSelection && (route.effectiveDevice?.isBluetooth == true) {
                    Text(L10n.t("settings.mic.bluetoothNotice"))
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkMuted)
                }

                if effectiveIsMicTesting {
                    HStack(spacing: 12) {
                        Text(L10n.t("settings.mic.testingHint"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(TZTheme.inkSecondary)

                        micSegmentedLevelMeter(level: effectiveMicTestLevel)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(TZTheme.recessedWell.opacity(0.82))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(TZTheme.hairline, lineWidth: 0.9)
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
        }
    }

    private func micSegmentedLevelMeter(level: Float) -> some View {
        let segmentCount = 18
        let litCount = max(1, Int(round(Float(segmentCount) * max(0.0, min(1.0, level)))))
        return HStack(spacing: 4) {
            ForEach(0..<segmentCount, id: \.self) { idx in
                let isLit = idx < litCount
                let frac = Double(idx) / Double(max(1, segmentCount - 1))
                let barColor: Color = frac < 0.65
                    ? Color(red: 0.07, green: 0.80, blue: 0.44)
                    : Color(red: 0.04, green: 0.72, blue: 0.86)
                Capsule()
                    .fill(isLit ? barColor : TZTheme.inkMuted.opacity(0.18))
                    .frame(width: 5.5, height: 14)
            }
        }
    }

    // MARK: Refined Authentic Apple-Grade Visual Previews (Matches v2-03!)

    private func appearancePreviewCard(_ opt: AppAppearanceOption) -> some View {
        let selected = (appState.llmConfig.appearance == opt)
        let isDarkUI = (scheme == .dark)

        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                appState.llmConfig.appearance = opt
            }
        } label: {
            VStack(spacing: 8) {
                // Soft miniature studio wallpaper behind crisp miniature macOS window
                ZStack {
                    LinearGradient(
                        colors: opt == .dark
                            ? [Color(red: 0.12, green: 0.14, blue: 0.24), Color(red: 0.08, green: 0.09, blue: 0.15)]
                            : [Color(red: 0.87, green: 0.89, blue: 0.96), Color(red: 0.93, green: 0.91, blue: 0.98)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    Group {
                        switch opt {
                        case .light:
                            miniMacWindow(dark: false)
                        case .dark:
                            miniMacWindow(dark: true)
                        case .system:
                            HStack(spacing: 0) {
                                miniMacWindow(dark: false).clipped()
                                miniMacWindow(dark: true).clipped()
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(opt == .dark ? 0.18 : 0.75), lineWidth: 0.7)
                    )
                    .shadow(color: Color.black.opacity(0.22), radius: 5, x: 0, y: 2.5)
                    .padding(7)
                }
                .frame(height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                HStack(spacing: 5) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? TZTheme.accent : TZTheme.inkMuted.opacity(0.45))
                    Text(opt.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? TZTheme.inkPrimary : TZTheme.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(8)
            .background(
                selected
                    ? (isDarkUI ? Color(red: 0.16, green: 0.16, blue: 0.28) : Color(red: 0.955, green: 0.950, blue: 1.000))
                    : TZTheme.recessedWell.opacity(0.50)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? TZTheme.accent.opacity(0.75) : TZTheme.cardBorder, lineWidth: selected ? 1.4 : 0.9)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func miniMacWindow(dark: Bool) -> some View {
        HStack(spacing: 0) {
            // Mini pearl-lavender / obsidian sidebar
            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 2.5) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 3.8, height: 3.8)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 3.8, height: 3.8)
                    Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25)).frame(width: 3.8, height: 3.8)
                }
                RoundedRectangle(cornerRadius: 2)
                    .fill(TZTheme.accent.opacity(dark ? 0.55 : 0.35))
                    .frame(height: 5)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10))
                    .frame(width: 18, height: 3.5)
                Spacer()
            }
            .padding(5)
            .frame(width: 34)
            .background(dark ? Color(red: 0.10, green: 0.11, blue: 0.16) : Color(red: 0.92, green: 0.91, blue: 0.96))

            // Mini main pane with tiny aurora card + stat pills
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(
                        LinearGradient(
                            colors: dark
                                ? [Color(red: 0.19, green: 0.20, blue: 0.36), Color(red: 0.12, green: 0.26, blue: 0.40)]
                                : [Color(red: 0.90, green: 0.91, blue: 1.00), Color(red: 0.82, green: 0.94, blue: 1.00)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(height: 12)
                HStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                        .frame(height: 11)
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                        .frame(height: 11)
                }
                Spacer()
            }
            .padding(5)
            .frame(maxWidth: .infinity)
            .background(dark ? Color(red: 0.06, green: 0.07, blue: 0.10) : Color.white)
        }
    }

    private func pillStylePreviewCard(_ opt: FloatingPillStyleOption) -> some View {
        let selected = (appState.llmConfig.floatingPillStyle == opt)
        let isDarkUI = (scheme == .dark)

        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                appState.llmConfig.floatingPillStyle = opt
            }
        } label: {
            VStack(spacing: 8) {
                // Unified refined studio backdrop across all 3 pill options!
                ZStack {
                    LinearGradient(
                        colors: isDarkUI
                            ? [Color(red: 0.10, green: 0.11, blue: 0.16), Color(red: 0.08, green: 0.09, blue: 0.13)]
                            : [Color(red: 0.91, green: 0.92, blue: 0.96), Color(red: 0.87, green: 0.89, blue: 0.95)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    miniCapsuleGraphic(for: opt)
                }
                .frame(height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                HStack(spacing: 5) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? TZTheme.accent : TZTheme.inkMuted.opacity(0.45))
                    Text(opt.title)
                        .font(.system(size: 12, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? TZTheme.inkPrimary : TZTheme.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(8)
            .background(
                selected
                    ? (isDarkUI ? Color(red: 0.16, green: 0.16, blue: 0.28) : Color(red: 0.955, green: 0.950, blue: 1.000))
                    : TZTheme.recessedWell.opacity(0.50)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? TZTheme.accent.opacity(0.75) : TZTheme.cardBorder, lineWidth: selected ? 1.4 : 0.9)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func miniCapsuleGraphic(for opt: FloatingPillStyleOption) -> some View {
        let isLightPill = (opt == .frostedLight)
        let isSplit = (opt == .system)

        return HStack(spacing: 7) {
            MobiusMarkView(size: 13.5, monochromeWhite: false)
            Canvas { ctx, size in
                let midY = size.height * 0.5
                for layer in (0..<3).reversed() {
                    var path = Path()
                    let phase = Double(layer) * 1.15 + 0.5
                    let freq = layer == 0 ? 2.6 : (layer == 1 ? 1.9 : 1.4)
                    let amp: CGFloat = (layer == 0 ? 5.6 : (layer == 1 ? 4.2 : 2.9))
                    for xInt in stride(from: 0, through: Int(size.width), by: 1) {
                        let x = CGFloat(xInt)
                        let norm = Double(x / max(1, size.width))
                        let env = pow(sin(norm * Double.pi), 1.25)
                        let y = midY + CGFloat(sin(norm * Double.pi * freq + phase) * Double(amp) * env)
                        if xInt == 0 { path.move(to: CGPoint(x: x, y: y)) }
                        else { path.addLine(to: CGPoint(x: x, y: y)) }
                    }
                    let lw: CGFloat = layer == 0 ? 1.7 : (layer == 1 ? 1.15 : 0.85)
                    let shading: GraphicsContext.Shading = layer == 0
                        ? .linearGradient(
                            Gradient(colors: isLightPill
                                ? [Color(red: 0.353, green: 0.275, blue: 0.910), Color(red: 0.08, green: 0.65, blue: 0.92)]
                                : [Color(red: 0.56, green: 0.50, blue: 1.00), Color(red: 0.24, green: 0.85, blue: 1.00)]),
                            startPoint: CGPoint(x: 0, y: midY),
                            endPoint: CGPoint(x: size.width, y: midY)
                        )
                        : .color((isLightPill ? TZTheme.accent : Color(red: 0.54, green: 0.50, blue: 1.0)).opacity(layer == 1 ? 0.45 : 0.22))
                    ctx.stroke(path, with: shading, style: StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: 44, height: 15)
        }
        .padding(.horizontal, 13)
        .frame(height: 28)
        .background(
            Group {
                if isLightPill {
                    Capsule().fill(Color.white.opacity(0.95))
                } else if isSplit {
                    Capsule().fill(
                        LinearGradient(
                            colors: [Color(red: 0.10, green: 0.11, blue: 0.15), Color(red: 0.26, green: 0.28, blue: 0.38)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                } else {
                    Capsule().fill(
                        LinearGradient(
                            colors: [Color(red: 0.13, green: 0.14, blue: 0.18), Color(red: 0.06, green: 0.07, blue: 0.09)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    LinearGradient(
                        colors: isLightPill
                            ? [Color.white, Color.black.opacity(0.10)]
                            : [Color.white.opacity(0.28), Color.white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
        )
        .shadow(color: Color.black.opacity(isLightPill ? 0.12 : 0.28), radius: 6, x: 0, y: 3)
    }

    // MARK: - Tab 2: 账户与关于

    private var accountTabContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            TZGroupedSection(title: L10n.t("settings.account.sectionTitle")) {
                if let user = appState.cloudUser {
                    let trial = user.effectiveTrial
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(trial.isUsable ? TZTheme.emerald : TZTheme.inkMuted)
                                        .frame(width: 7.5, height: 7.5)
                                    Text(user.displayAccountName)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(TZTheme.inkPrimary)
                                }
                                Text(L10n.f("settings.account.usageSummary", appState.totalCharactersDictated, appState.estimatedTimeSavedHours))
                                    .font(TZFont.mono(11.5))
                                    .foregroundStyle(TZTheme.inkMuted)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(trial.isUsable ? "\(trial.remainingPercent)%" : (trial.isExpired ? L10n.t("settings.account.expired") : L10n.t("settings.account.exhausted")))
                                    .font(TZFont.metric(24))
                                    .foregroundStyle(trial.isUsable ? (trial.isLow ? TZTheme.amber : TZTheme.emerald) : TZTheme.amber)
                                Text(trial.daysRemaining.map { trial.isUsable ? ($0 > 0 ? L10n.f("settings.account.daysLeft", $0) : L10n.t("engines.vip.permanentBadge")) : L10n.t("settings.account.trialEnded") } ?? L10n.t("engines.vip.permanentBadge"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(TZTheme.inkMuted)
                            }
                        }

                        TZHairline()

                        HStack(spacing: 8) {
                            Button(L10n.t("settings.account.manageEngines")) {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    appState.selectedTab = .engines
                                }
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true))

                            Button(L10n.t("settings.account.apiGuide")) {
                                NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true))

                            Spacer()

                            Button(L10n.t("settings.account.refresh")) { Task { await appState.refreshCloudAccount() } }
                                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                            Button(L10n.t("settings.account.signOut")) { appState.logoutCloudAccount() }
                                .buttonStyle(TZSecondaryButtonStyle(compact: true, destructive: true))
                        }
                    }
                    .padding(18)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.t("settings.account.guestTitle"))
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundStyle(TZTheme.inkPrimary)
                                Text(L10n.t("settings.account.guestSubtitle"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(TZTheme.inkSecondary)
                            }
                            Spacer()
                            Button(L10n.t("settings.account.claimNow")) {
                                appState.enginePanelTargetMode = .official
                                withAnimation(.easeOut(duration: 0.14)) {
                                    appState.selectedTab = .engines
                                }
                            }
                            .buttonStyle(TZPrimaryButtonStyle(compact: true, capsule: true))
                        }
                    }
                    .padding(18)
                }
            }

            TZGroupedSection(title: L10n.t("settings.about.sectionTitle")) {
                HStack(spacing: 12) {
                    TZBrandEmblemView(size: 36, language: appState.resolvedAppLanguage)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text(L10n.t("brand.name"))
                                .font(TZFont.brand(15.5))
                                .foregroundStyle(TZTheme.inkPrimary)
                            Text("v\(appState.currentAppVersion)")
                                .font(TZFont.mono(11))
                                .foregroundStyle(TZTheme.inkMuted)
                        }
                        Text(appState.availableUpdate.map { L10n.f("settings.about.updateAvailable", $0.effectiveMacOSTag) } ?? L10n.t("settings.about.upToDate"))
                            .font(.system(size: 12))
                            .foregroundStyle(TZTheme.inkSecondary)
                    }
                    Spacer()
                    Button(L10n.t("settings.perm.onboarding")) {
                        appState.showOnboardingSheet = true
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                    Button(L10n.t("settings.about.apiGuide")) {
                        NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                    if appState.availableUpdate != nil {
                        Button(appState.isInstallingUpdate ? L10n.t("update.installing") : L10n.t("settings.about.upgradeRestart")) {
                            Task { await appState.installAvailableUpdate() }
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                        .disabled(appState.isInstallingUpdate)
                    } else {
                        Button(appState.isCheckingForUpdate ? L10n.t("update.checking") : L10n.t("update.check")) {
                            Task { await appState.checkForUpdates(manual: true) }
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))
                        .disabled(appState.isCheckingForUpdate)
                    }
                }
                .padding(16)

                if appState.isInstallingUpdate {
                    TZHairline()
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: appState.updateDownloadProgress).tint(TZTheme.accent)
                        Text(appState.updateStatusText)
                            .font(TZFont.mono(11))
                            .foregroundStyle(TZTheme.inkSecondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: Row Helpers

    private func settingsControlRow<Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder control: () -> Content
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(TZTheme.inkMuted)
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12.5)
    }

    private func settingsSwitchRow(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(tint.opacity(0.13))
                    .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).strokeBorder(tint.opacity(0.20), lineWidth: 0.7))
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(TZTheme.inkMuted)
            }

            Spacer()

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(TZTheme.accent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10.5)
    }
}
