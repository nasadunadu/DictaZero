import SwiftUI
import AppKit

// MARK: - Settings View (General, Shortcuts, Appearance & Account)

struct SettingsView: View {
    @ObservedObject var appState: AppState
    var previewMicDevicesOverride: [AudioInputDevice]? = nil
    var previewIsMicTestingOverride: Bool? = nil
    var previewMicTestLevelOverride: Float? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 13) {
                Text("设置")
                    .font(TZFont.title(24))
                    .foregroundStyle(TZTheme.inkPrimary)

                TZSegmentedBar(
                    items: SettingsSectionTab.allCases.map { tab in
                        TZSegmentedBar.Item(
                            title: tab.rawValue,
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
            TZGroupedSection(title: "快捷键与交互") {
                // Row 1: Primary Dictation Hotkey
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("语音听写快捷键")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        Text("在任意输入框按下原语种听写上屏")
                            .font(.system(size: 11.5))
                            .foregroundStyle(TZTheme.inkMuted)
                    }

                    Spacer()

                    if appState.isRecordingShortcut {
                        HStack(spacing: 7) {
                            Text("按下任意修饰键或组合键…")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5.5)
                                .background(Capsule().fill(TZTheme.accent))
                            Button("取消") { appState.cancelShortcutCapture() }
                                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                        }
                    } else {
                        TZKeycapView(label: appState.activeTriggerCompactLabel, size: .medium, highlighted: true)

                        Menu("切换预设") {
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
                                Text("录制")
                            }
                        }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                TZHairline(leadingInset: 16)

                // Row 2: Voice Translation Hotkey + Nested Language Direction Strip
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("语音翻译快捷键")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(TZTheme.inkPrimary)
                                Text("Beta")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(TZTheme.cyan)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(TZTheme.cyan.opacity(0.14))
                                    .clipShape(Capsule())
                                    .overlay(Capsule().strokeBorder(TZTheme.cyan.opacity(0.32), lineWidth: 0.7))
                            }
                            Text("按此键说话，先纠错原稿、再按纠错稿翻译直上屏")
                                .font(.system(size: 11.5))
                                .foregroundStyle(TZTheme.inkMuted)
                        }

                        Spacer()

                        Toggle("", isOn: $appState.llmConfig.enableTranslationHotkey)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(TZTheme.accent)

                        if appState.llmConfig.enableTranslationHotkey {
                            if appState.isRecordingTranslateShortcut {
                                HStack(spacing: 7) {
                                    Text("按下任意修饰键或组合键…")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 5.5)
                                        .background(Capsule().fill(TZTheme.cyan))
                                    Button("取消") { appState.cancelShortcutCapture() }
                                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                                }
                            } else {
                                TZKeycapView(label: appState.activeTranslateTriggerCompactLabel, size: .medium, highlighted: false)

                                Menu("切换预设") {
                                    ForEach(TriggerKeyOption.presetMatrixOrder) { opt in
                                        Button {
                                            appState.setTranslateTriggerKey(opt)
                                        } label: {
                                            HStack {
                                                Text(opt.displayName)
                                                if appState.translateTriggerKey == opt {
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
                                    appState.startShortcutCapture(for: .translate)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "record.circle")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(TZTheme.cyan)
                                        Text("录制")
                                    }
                                }
                                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                            }
                        }
                    }

                    if appState.llmConfig.enableTranslationHotkey {
                        HStack(spacing: 8) {
                            Text("翻译语种")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(TZTheme.inkSecondary)

                            HStack(spacing: 4) {
                                Text("说话语言")
                                    .font(.system(size: 11))
                                    .foregroundStyle(TZTheme.inkMuted)
                                Picker("", selection: Binding(
                                    get: { appState.translationSourceOption },
                                    set: { appState.setTranslationSource($0) }
                                )) {
                                    ForEach(TranslationSourceOption.allOptions) { srcOpt in
                                        Text(srcOpt.displayName).tag(srcOpt)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .fixedSize()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(TZTheme.cardElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.9))

                            Button {
                                appState.swapTranslationLanguages()
                            } label: {
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(TZTheme.accent)
                                    .frame(width: 26, height: 26)
                                    .background(TZTheme.cardElevated)
                                    .clipShape(Circle())
                                    .overlay(Circle().strokeBorder(TZTheme.cardBorder, lineWidth: 0.9))
                            }
                            .buttonStyle(.plain)
                            .help("互换说话语言与目标语种")

                            HStack(spacing: 4) {
                                Text("翻译为")
                                    .font(.system(size: 11))
                                    .foregroundStyle(TZTheme.inkMuted)
                                Picker("", selection: Binding(
                                    get: { appState.llmConfig.translationTargetLanguage },
                                    set: { appState.setTranslationTarget($0) }
                                )) {
                                    ForEach(TranslationLanguage.allCases) { targetOpt in
                                        Text(targetOpt.displayName).tag(targetOpt)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .fixedSize()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(TZTheme.cardElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(TZTheme.cardBorder, lineWidth: 0.9))

                            Spacer(minLength: 4)

                            Text("Top 10 语种 · 复用\(appState.isOfficialCloudTrialActive ? "超级 VIP" : appState.llmConfig.selectedProvider.shortName)")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(TZTheme.inkMuted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(TZTheme.accentSoft.opacity(0.65))
                                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8.5)
                        .background(TZTheme.recessedWell.opacity(0.78))
                        .clipShape(RoundedRectangle(cornerRadius: 10.5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10.5, style: .continuous)
                                .strokeBorder(TZTheme.hairline, lineWidth: 0.9)
                        )

                        if appState.needsCloudASRHintForTranslationSource {
                            HStack(spacing: 5) {
                                Image(systemName: "info.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(TZTheme.amber)
                                Text("离线 SenseVoice 仅支持中/英/日/韩语音输入，说「\(appState.translationSourceOption.displayName)」建议切换超级 VIP 或云端语音识别")
                                    .font(.system(size: 11))
                                    .foregroundStyle(TZTheme.amber)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)

                TZHairline(leadingInset: 16)

                settingsControlRow(title: "触发方式", subtitle: "听写与翻译通用 · 录音中按 Esc 随时取消并撤回已上屏草稿") {
                    TZSegmentedBar(
                        items: [
                            .init(title: "点按启停", isSelected: appState.triggerBehavior == .tapToggle) {
                                appState.triggerBehavior = .tapToggle
                            },
                            .init(title: "按住说话", isSelected: appState.triggerBehavior == .holdToTalk) {
                                appState.triggerBehavior = .holdToTalk
                            }
                        ],
                        compact: true
                    )
                    .frame(width: 210)
                }

                TZHairline(leadingInset: 16)

                settingsControlRow(title: "上屏方式", subtitle: "支持前端实时逐字跳出或说完瞬间贴入") {
                    TZSegmentedBar(
                        items: [
                            .init(title: "逐字流式", isSelected: appState.llmConfig.enableLiveInlineTyping) {
                                appState.llmConfig.enableLiveInlineTyping = true
                            },
                            .init(title: "松手瞬贴", isSelected: !appState.llmConfig.enableLiveInlineTyping) {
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
            TZGroupedSection(title: "外观与悬浮胶囊") {
                VStack(alignment: .leading, spacing: 15) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("界面外观")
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
                        Text("悬浮听写胶囊")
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
            TZGroupedSection(title: "智能体验") {
                settingsSwitchRow(icon: "pause.circle.fill", tint: TZTheme.accent, title: "听写时自动暂停媒体并静音", subtitle: "开始说话暂停音乐/视频并防漏音，结束自动续播", isOn: $appState.llmConfig.enableAutoMuteDuringDictation)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "hare.fill", tint: TZTheme.emerald, title: "28 字内短句免检直通", subtitle: "干净短句跳过云端排版，极速落字", isOn: $appState.llmConfig.enableFastBypassForShortPhrases)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "waveform.and.mic", tint: TZTheme.cyan, title: "气声耳语自动增益 (25dB)", subtitle: "办公室小声说话也能清晰识别", isOn: $appState.llmConfig.enableWhisperAGC)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "textformat.abc", tint: TZTheme.accent, title: "中英文盘古留白与数字规整", subtitle: "自动在中文与英文数字间补齐空格", isOn: $appState.llmConfig.enablePanguSpacing)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "brain.head.profile", tint: TZTheme.amber, title: "改字无感自学习词库", subtitle: "监测到手动修正专有名词时自动沉淀", isOn: $appState.llmConfig.enableAutoLearn)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "bubble.left.fill", tint: TZTheme.cyan, title: "聊天与终端去句末句号", subtitle: "在飞书、微信与终端中输出更自然", isOn: $appState.llmConfig.stripTrailingPeriodInChatApps)
                TZHairline(leadingInset: 54)
                settingsSwitchRow(icon: "dock.rectangle", tint: TZTheme.inkSecondary, title: "在程序坞 (Dock) 显示图标", subtitle: "关闭后仅静默常驻顶部菜单栏", isOn: $appState.llmConfig.showInDock)
            }

            // Permissions & Maintenance
            TZGroupedSection(title: "系统权限与维护") {
                HStack(spacing: 8) {
                    TZPermissionPill(title: "麦克风", ok: appState.micAuthorized)
                    TZPermissionPill(title: "辅助功能上屏", ok: appState.accessibilityGranted)
                    Spacer()
                    Button("请求权限") { appState.requestAllPermissions() }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                    Button("重置缓存") { appState.resetStaleTCCAndOpenSettings() }
                        .buttonStyle(TZSecondaryButtonStyle(compact: true))
                    Button("新手引导") { appState.showOnboardingSheet = true }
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
        let activeName = route.effectiveDevice?.name ?? "系统默认麦克风"
        let rateSuffix = route.effectiveDevice?.sampleRateLabel ?? ""
        let isDisconnected = route.isPreferredDisconnected
        let showPicker = effectiveShouldShowMicPicker
        let dotColor = isDisconnected ? TZTheme.amber : Color(red: 0.07, green: 0.80, blue: 0.44)
        let savedName = appState.llmConfig.preferredMicDeviceName.trimmingCharacters(in: .whitespacesAndNewlines)

        let subtitleText: String = {
            if isDisconnected {
                let offlineLabel = savedName.isEmpty ? "外接设备" : savedName
                return "「\(offlineLabel)」已断开（等待重连）· 暂由 \(activeName) 代录"
            }
            if !showPicker {
                return rateSuffix.isEmpty ? "当前使用：\(activeName)" : "当前使用：\(activeName) · \(rateSuffix)"
            }
            if route.reason == .bluetoothA2DPBypass {
                return "当前使用：\(activeName)（智能保护蓝牙音质）"
            }
            return rateSuffix.isEmpty ? "当前使用：\(activeName)" : "当前使用：\(activeName) · \(rateSuffix)"
        }()

        TZGroupedSection(title: "麦克风与音频输入") {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("输入设备")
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
                                Text("自动（推荐）").tag("auto")
                                if isDisconnected {
                                    let offlineLabel = savedName.isEmpty ? "已选设备" : savedName
                                    Text("\(offlineLabel)（离线）").tag(appState.llmConfig.preferredMicDeviceUID)
                                }
                                ForEach(AudioInputDeviceCategory.allCases, id: \.rawValue) { cat in
                                    let catDevices = effectiveMicDevices.filter { $0.category == cat }
                                    if !catDevices.isEmpty {
                                        Section(cat.sectionTitle) {
                                            ForEach(catDevices) { dev in
                                                Text(dev.isBluetooth ? "\(dev.name)（通话模式）" : dev.name).tag(dev.uid)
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
                            Text(effectiveIsMicTesting ? "停止测音" : "测音")
                        }
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true))
                }

                if route.reason == .explicitUserSelection && (route.effectiveDevice?.isBluetooth == true) {
                    Text("提示：录音期间蓝牙耳机将短暂切为通话模式（约 1~5 秒），松手后立即恢复高音质立体声。")
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkMuted)
                }

                if effectiveIsMicTesting {
                    HStack(spacing: 12) {
                        Text("正在测音 · 说话查看音量")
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
            TZGroupedSection(title: "TypeZero 账户") {
                if let user = appState.cloudUser {
                    let trial = user.effectiveTrial
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(trial.isUsable ? TZTheme.emerald : TZTheme.inkMuted)
                                        .frame(width: 7.5, height: 7.5)
                                    Text(user.email)
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(TZTheme.inkPrimary)
                                }
                                Text(String(format: "已累计开口成文 %d 字 · 省时约 %.1f 小时", appState.totalCharactersDictated, appState.estimatedTimeSavedHours))
                                    .font(TZFont.mono(11.5))
                                    .foregroundStyle(TZTheme.inkMuted)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(trial.isUsable ? "\(trial.remainingPercent)%" : (trial.isExpired ? "已到期" : "已用完"))
                                    .font(TZFont.metric(24))
                                    .foregroundStyle(trial.isUsable ? (trial.isLow ? TZTheme.amber : TZTheme.emerald) : TZTheme.amber)
                                Text(trial.daysRemaining.map { trial.isUsable ? "自研引擎 · 剩 \($0) 天" : "1 个月体验已结束" } ?? "自研云端引擎")
                                    .font(.system(size: 11))
                                    .foregroundStyle(TZTheme.inkMuted)
                            }
                        }

                        TZHairline()

                        HStack(spacing: 8) {
                            Button("管理语音/文字引擎") {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    appState.selectedTab = .engines
                                }
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true))

                            Button("API 开通教程 ↗") {
                                NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
                            }
                            .buttonStyle(TZSecondaryButtonStyle(compact: true))

                            Spacer()

                            Button("刷新状态") { Task { await appState.refreshCloudAccount() } }
                                .buttonStyle(TZSecondaryButtonStyle(compact: true))
                            Button("退出登录") { appState.logoutCloudAccount() }
                                .buttonStyle(TZSecondaryButtonStyle(compact: true, destructive: true))
                        }
                    }
                    .padding(18)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("登录账号，免费领取 1 个月 TypeZero 自研云端引擎")
                                    .font(.system(size: 14.5, weight: .bold))
                                    .foregroundStyle(TZTheme.inkPrimary)
                                Text("赠送 30 天（300 分钟语音识别 + 1,500 次智能成文），零配置开箱即用")
                                    .font(.system(size: 12))
                                    .foregroundStyle(TZTheme.inkSecondary)
                            }
                            Spacer()
                            Button("立即去领取 →") {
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

            TZGroupedSection(title: "官方增容码 / 老友兑换码") {
                VStack(alignment: .leading, spacing: 10) {
                    TZVoucherDrawerView(appState: appState)
                }
                .padding(16)
            }

            TZGroupedSection(title: "软件更新与关于") {
                HStack(spacing: 12) {
                    TZBrandEmblemView(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text("TypeZero")
                                .font(TZFont.brand(15.5))
                                .foregroundStyle(TZTheme.inkPrimary)
                            Text("v\(appState.currentAppVersion)")
                                .font(TZFont.mono(11))
                                .foregroundStyle(TZTheme.inkMuted)
                        }
                        Text(appState.availableUpdate.map { "发现新版本 \($0.tag)，支持应用内校验无损升级" } ?? "当前已是最新版本")
                            .font(.system(size: 12))
                            .foregroundStyle(TZTheme.inkSecondary)
                    }
                    Spacer()
                    Button("新手引导") {
                        appState.showOnboardingSheet = true
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                    Button("API 配置教程 ↗") {
                        NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: true, capsule: true))

                    if appState.availableUpdate != nil {
                        Button(appState.isInstallingUpdate ? "更新中…" : "一键升级并重启") {
                            Task { await appState.installAvailableUpdate() }
                        }
                        .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                        .disabled(appState.isInstallingUpdate)
                    } else {
                        Button(appState.isCheckingForUpdate ? "检查中…" : "检查更新") {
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
