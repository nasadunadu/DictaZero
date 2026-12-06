import SwiftUI
import AppKit
import AVFoundation

// MARK: - Minimalist 8-Step First-Launch Onboarding Wizard (Shandianshuo-Inspired)
// 1. Welcome  2. Hotkey  3. Direct Speak  4. Smart Polish & Bilingual
// 5. Work Role  6. Privacy by Design  7. Permissions  8. Choose Mode (Official Redeem / Custom API)

struct OnboardingSheetView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var scheme
    @AppStorage("tz_onboarding_work_role") private var selectedWorkRole: String = "产品经理"

    private enum Step: Int, CaseIterable {
        case welcome = 0
        case hotkey = 1
        case directSpeak = 2
        case smartPolish = 3
        case workRole = 4
        case privacy = 5
        case permissions = 6
        case chooseMode = 7
    }

    private enum LaunchEngineChoice {
        case official
        case custom
    }

    @State private var step: Step
    @State private var movingForward: Bool = true
    @State private var engineChoice: LaunchEngineChoice = .official

    private let workRoles: [String] = [
        "销售", "客服", "市场", "运营",
        "招聘", "顾问", "创业者", "产品经理",
        "内容创作者", "写作者", "教育工作者", "法律从业者",
        "开发者", "学生", "其他"
    ]

    init(appState: AppState, initialStep: Int? = nil) {
        self.appState = appState
        let maxIdx = Step.allCases.count - 1
        let resolved: Step = {
            if let s = initialStep, let st = Step(rawValue: max(0, min(maxIdx, s - 1))) {
                return st
            }
            if let arg = CommandLine.arguments.first(where: { $0.hasPrefix("--onboarding-step=") }),
               let raw = Int(arg.replacingOccurrences(of: "--onboarding-step=", with: "")),
               let st = Step(rawValue: max(0, min(maxIdx, raw - 1))) {
                return st
            }
            return .welcome
        }()
        self._step = State(initialValue: resolved)
    }

    private var surfaceBg: Color {
        scheme == .dark ? Color(red: 0.09, green: 0.095, blue: 0.115) : Color.white
    }

    private var subtleCardBg: Color {
        scheme == .dark ? Color.white.opacity(0.055) : Color(red: 0.973, green: 0.976, blue: 0.984)
    }

    private var subtleBorder: Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.07)
    }

    var body: some View {
        VStack(spacing: 0) {
            topChromeBar
                .frame(height: 30)
                .padding(.horizontal, 28)
                .padding(.top, 20)

            ZStack {
                switch step {
                case .welcome:
                    welcomeScreen.transition(stepTransition)
                case .hotkey:
                    hotkeyScreen.transition(stepTransition)
                case .directSpeak:
                    directSpeakScreen.transition(stepTransition)
                case .smartPolish:
                    smartPolishScreen.transition(stepTransition)
                case .workRole:
                    workRoleScreen.transition(stepTransition)
                case .privacy:
                    privacyScreen.transition(stepTransition)
                case .permissions:
                    permissionsScreen.transition(stepTransition)
                case .chooseMode:
                    chooseModeScreen.transition(stepTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 44)

            bottomDotsBar
                .padding(.top, 14)
                .padding(.bottom, 22)
        }
        .frame(width: 700, height: 560)
        .background(surfaceBg)
        .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
    }

    private var stepTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: movingForward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: movingForward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private func goTo(_ target: Step) {
        movingForward = target.rawValue >= step.rawValue
        withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
            step = target
        }
    }

    private func goNext() {
        if let next = Step(rawValue: step.rawValue + 1) {
            goTo(next)
        }
    }

    private func goPrev() {
        if let prev = Step(rawValue: step.rawValue - 1) {
            goTo(prev)
        }
    }

    // MARK: - Top Chrome & Bottom Progress Dots

    private var topChromeBar: some View {
        HStack {
            if step != .welcome {
                Button {
                    goPrev()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("上一步")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .foregroundStyle(TZTheme.inkSecondary)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 64)
            }

            Spacer()

            Button {
                appState.completeOnboarding()
            } label: {
                Text("跳过")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(TZTheme.inkMuted)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var bottomDotsBar: some View {
        HStack(spacing: 8) {
            ForEach(Step.allCases, id: \.rawValue) { item in
                Circle()
                    .fill(item == step ? TZTheme.inkPrimary : TZTheme.inkMuted.opacity(0.32))
                    .frame(width: item == step ? 6.5 : 5.5, height: item == step ? 6.5 : 5.5)
                    .animation(.easeOut(duration: 0.18), value: step)
            }
        }
    }

    private func primaryPillButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14.5, weight: .semibold))
                .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                .frame(width: 210, height: 46)
                .background(
                    Capsule()
                        .fill(
                            scheme == .dark
                                ? Color.white
                                : Color(red: 0.08, green: 0.085, blue: 0.105)
                        )
                        .shadow(color: Color.black.opacity(scheme == .dark ? 0.25 : 0.16), radius: 10, y: 4)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Step 1: Welcome

    private var welcomeScreen: some View {
        VStack(spacing: 0) {
            Spacer()

            TZBrandEmblemView(size: 74, language: appState.resolvedAppLanguage)
                .shadow(color: TZTheme.accent.opacity(0.24), radius: 18, y: 8)
                .padding(.bottom, 22)

            Text("\(L10n.t("brand.name"))，你的全场景语音助理")
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(TZTheme.inkPrimary)
                .padding(.bottom, 10)

            Text("无论写文档、回消息、写代码还是和 AI 对话，都帮你更快成稿")
                .font(.system(size: 14.5))
                .foregroundStyle(TZTheme.inkSecondary)
                .padding(.bottom, 34)

            primaryPillButton("开始使用") {
                goNext()
            }

            Spacer()
        }
    }

    // MARK: - Step 2: Hotkey Visual

    private var hotkeyScreen: some View {
        let keyLabel = appState.activeTriggerCompactLabel
        let quickChoices: [(TriggerKeyOption, String)] = [
            (.rightOption, "右 Option"),
            (.rightCommand, "右 Command"),
            (.fnKey, "Fn 键")
        ]

        return VStack(spacing: 0) {
            Spacer(minLength: 10)

            Text("在任何应用，按 \(keyLabel) 唤起")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(TZTheme.inkPrimary)

            Spacer(minLength: 32)

            // Minimalist Keyboard Visual (Spacebar + Command + Option)
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                subtleCardBg.opacity(0.25),
                                scheme == .dark ? Color.white.opacity(0.08) : Color(red: 0.96, green: 0.965, blue: 0.978)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 210, height: 74)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(subtleBorder, lineWidth: 1)
                    )

                keyboardCap(
                    symbol: "⌘",
                    label: "command",
                    highlighted: appState.triggerKey == .rightCommand || appState.triggerKey == .leftCommand
                )

                keyboardCap(
                    symbol: "⌥",
                    label: "option",
                    highlighted: appState.triggerKey == .rightOption || appState.triggerKey == .leftOption
                )
            }
            .padding(.bottom, 26)

            // Subtle trigger selector
            HStack(spacing: 8) {
                ForEach(quickChoices, id: \.0.rawValue) { opt, title in
                    let active = (appState.triggerKey == opt)
                    Button(title) {
                        appState.triggerKey = opt
                    }
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? TZTheme.accent : TZTheme.inkSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(active ? TZTheme.accentSoft : subtleCardBg)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(active ? TZTheme.accent.opacity(0.45) : subtleBorder, lineWidth: 1))
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 30)

            primaryPillButton("继续") {
                goNext()
            }
            .padding(.bottom, 6)
        }
    }

    private func keyboardCap(symbol: String, label: String, highlighted: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            Text(symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(highlighted ? TZTheme.accent : TZTheme.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
            Text(label)
                .font(.system(size: 12.5, weight: highlighted ? .semibold : .medium))
                .foregroundStyle(highlighted ? TZTheme.accent : TZTheme.inkSecondary)
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(width: 90, height: 74)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(scheme == .dark ? Color(red: 0.14, green: 0.15, blue: 0.19) : Color.white)
                .shadow(
                    color: highlighted ? TZTheme.accent.opacity(0.28) : Color.black.opacity(0.08),
                    radius: highlighted ? 16 : 6,
                    y: highlighted ? 4 : 3
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(highlighted ? TZTheme.accent.opacity(0.65) : subtleBorder, lineWidth: highlighted ? 1.5 : 1)
        )
    }

    // MARK: - Step 3: Hold to Speak Demo

    private var directSpeakScreen: some View {
        VStack(spacing: 0) {
            Text("按住直接说")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(TZTheme.inkPrimary)
                .padding(.top, 8)
                .padding(.bottom, 22)

            // Simulated chat / dictation card
            VStack(alignment: .leading, spacing: 12) {
                Text("这个项目现在进展怎么样？")
                    .font(.system(size: 13))
                    .foregroundStyle(TZTheme.inkPrimary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(scheme == .dark ? Color.white.opacity(0.08) : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(subtleBorder, lineWidth: 0.8))

                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)
                        .padding(.top, 2)
                    Text("目前整体进展顺利，第一版已经完成，这两天在做最后一轮测试；没问题的话预计周五上线，上线后会把后续优化计划整理同步给大家。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(TZTheme.accent)
                        .lineSpacing(3)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(TZTheme.accentSoft.opacity(scheme == .dark ? 0.35 : 0.65))
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(TZTheme.accent.opacity(0.22), lineWidth: 0.9))

                HStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Text("直接说")
                            .font(.system(size: 11.5, weight: .semibold))
                        Rectangle().fill(Color.white.opacity(0.28)).frame(width: 1, height: 11)
                        Image(systemName: "waveform")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color(red: 0.08, green: 0.085, blue: 0.105)))
                    Spacer()
                }
                .padding(.top, 2)
            }
            .padding(16)
            .frame(maxWidth: 460)
            .background(subtleCardBg)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(subtleBorder, lineWidth: 1))
            .padding(.bottom, 22)

            HStack(spacing: 16) {
                keyboardCap(symbol: keySymbol, label: keyShortName, highlighted: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("按住开始说话，松开自动上屏")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text("自动去除口语赘词与停顿，输出流畅整洁的文字（双击可免提长录）")
                        .font(.system(size: 12.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
            }
            .frame(maxWidth: 460, alignment: .leading)

            Spacer(minLength: 20)

            primaryPillButton("继续") {
                goNext()
            }
            .padding(.bottom, 6)
        }
    }

    // MARK: - Step 4: Smart Polish & Bilingual Demo

    private var smartPolishScreen: some View {
        VStack(spacing: 0) {
            Text("智能整理与双语直出")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(TZTheme.inkPrimary)
                .padding(.top, 8)
                .padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(TZTheme.inkMuted)
                    Text("“嗯那个…下周二下午三点我们同步一下 \(L10n.t("brand.shortName")) 的发版节奏，顺便发份英文纪要”")
                        .font(.system(size: 12.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                        .lineLimit(2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(scheme == .dark ? Color.white.opacity(0.06) : Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    Text("Let's sync on the DictaZero release schedule next Tuesday at 3:00 PM, and share the meeting notes in English.")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(TZTheme.inkPrimary)
                        .lineSpacing(3)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(scheme == .dark ? Color.white.opacity(0.08) : Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(TZTheme.accent.opacity(0.28), lineWidth: 1))

                HStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("智能成文 · 双语翻译")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [TZTheme.accent, Color(red: 0.16, green: 0.64, blue: 0.88)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .shadow(color: TZTheme.accent.opacity(0.35), radius: 10, y: 3)
                    )
                    Spacer()
                }
            }
            .padding(16)
            .frame(maxWidth: 460)
            .background(subtleCardBg)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(subtleBorder, lineWidth: 1))
            .padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 4) {
                Text("专属词库纠偏 + 多场景风格 + 中英日互译")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text("写代码、写邮件、聊微信自动匹配语气，支持说中文直接输出地道英文或日文")
                    .font(.system(size: 12.5))
                    .foregroundStyle(TZTheme.inkSecondary)
            }
            .frame(maxWidth: 460, alignment: .leading)

            Spacer(minLength: 20)

            primaryPillButton("继续") {
                goNext()
            }
            .padding(.bottom, 6)
        }
    }

    // MARK: - Step 5: Work Role Picker

    private var workRoleScreen: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)

        return VStack(spacing: 0) {
            Text("你主要做什么工作？")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(TZTheme.inkPrimary)
                .padding(.top, 8)
                .padding(.bottom, 6)

            Text("让 \(L10n.t("brand.shortName")) 更懂你的表达习惯与常用场景")
                .font(.system(size: 13.5))
                .foregroundStyle(TZTheme.inkSecondary)
                .padding(.bottom, 26)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(workRoles, id: \.self) { role in
                    let isSelected = (selectedWorkRole == role)
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            selectedWorkRole = role
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(role)
                                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? TZTheme.accent : TZTheme.inkPrimary)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(TZTheme.accent)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(isSelected ? TZTheme.accentSoft.opacity(scheme == .dark ? 0.35 : 0.7) : subtleCardBg)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(isSelected ? TZTheme.accent : subtleBorder, lineWidth: isSelected ? 1.4 : 0.9)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 540)

            Spacer(minLength: 24)

            primaryPillButton("继续") {
                goNext()
            }
            .padding(.bottom, 6)
        }
    }

    // MARK: - Step 6: Privacy by Design

    private var privacyScreen: some View {
        VStack(spacing: 0) {
            Text("设计上保护隐私")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(TZTheme.inkPrimary)
                .padding(.top, 8)
                .padding(.bottom, 6)

            Text("数据留在本地，模型服务由你选择")
                .font(.system(size: 13.5))
                .foregroundStyle(TZTheme.inkSecondary)
                .padding(.bottom, 24)

            VStack(spacing: 12) {
                privacyRow(
                    icon: "internaldrive",
                    title: "保存在这台设备上",
                    desc: "你的历史记录、个人词库和设置均保存在本机，\(L10n.t("brand.name"))不会在云端收集或存储这些数据"
                )
                privacyRow(
                    icon: "slider.horizontal.3",
                    title: "选择你信任的模型服务商",
                    desc: "可以使用\(L10n.t("brand.shortName"))自研大模型，也可以接入自己的 API Key，或切换本地离线模型"
                )
                privacyRow(
                    icon: "checkmark.shield",
                    title: "不用于模型训练",
                    desc: "我们不会收集或使用你的语音、转写文本或历史记录来训练任何模型"
                )
            }
            .frame(maxWidth: 500)

            Spacer(minLength: 22)

            primaryPillButton("继续") {
                goNext()
            }
            .padding(.bottom, 6)
        }
    }

    private func privacyRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                Circle()
                    .fill(TZTheme.accentSoft.opacity(scheme == .dark ? 0.45 : 0.85))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(TZTheme.accent)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(desc)
                    .font(.system(size: 12.5))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(subtleCardBg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(subtleBorder, lineWidth: 0.9))
    }

    // MARK: - Step 7: Required Permissions

    private var permissionsScreen: some View {
        VStack(spacing: 0) {
            Text("开启必要权限")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(TZTheme.inkPrimary)
                .padding(.top, 8)
                .padding(.bottom, 28)

            VStack(spacing: 12) {
                permissionRow(
                    icon: "accessibility",
                    title: "辅助功能",
                    desc: "让\(L10n.t("brand.name"))在任何应用里帮你实时上屏",
                    granted: appState.accessibilityGranted
                ) {
                    _ = ContextInjector.isAccessibilityTrusted(promptIfNeeded: true)
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }

                permissionRow(
                    icon: "mic.fill",
                    title: "麦克风",
                    desc: "将你说的话精准转换成文字",
                    granted: appState.micAuthorized
                ) {
                    appState.requestAllPermissions()
                }
            }
            .frame(maxWidth: 500)

            Spacer(minLength: 30)

            primaryPillButton("继续") {
                goNext()
            }
            .padding(.bottom, 6)
        }
    }

    private func permissionRow(icon: String, title: String, desc: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(TZTheme.accent)
                    .frame(width: 40, height: 40)
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(TZTheme.inkPrimary)
                Text(desc)
                    .font(.system(size: 12.5))
                    .foregroundStyle(TZTheme.inkSecondary)
            }

            Spacer()

            if granted {
                HStack(spacing: 4) {
                    Text("已允许")
                        .font(.system(size: 13, weight: .medium))
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .bold))
                }
                .foregroundStyle(TZTheme.accent)
            } else {
                Button("去开启", action: action)
                    .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .background(subtleCardBg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(subtleBorder, lineWidth: 0.9))
    }

    // MARK: - Step 8: Choose How to Use TypeZero (Official Redeem vs Custom API)

    private var chooseModeScreen: some View {
        VStack(spacing: 0) {
            Text("选择如何使用 \(L10n.t("brand.name"))")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(TZTheme.inkPrimary)
                .padding(.top, 8)
                .padding(.bottom, 24)

            VStack(spacing: 12) {
                modeChoiceCard(
                    selected: engineChoice == .official,
                    icon: "crown.fill",
                    iconBg: Color(red: 0.08, green: 0.085, blue: 0.11),
                    iconFg: Color(red: 0.98, green: 0.78, blue: 0.24),
                    title: "使用 \(L10n.t("brand.shortName"))官方自研大模型",
                    badge: "推荐",
                    subtitle: "免配置 API Key，输入兑换码永久累加使用，用完续兑即可"
                ) {
                    withAnimation(.easeOut(duration: 0.15)) { engineChoice = .official }
                }

                if engineChoice == .official {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("有官方兑换码？直接粘贴（如 TZV-XXXX-XXXX，可稍后）", text: $appState.vipRedeemCodeInput)
                                .tzRecessedInput(compact: true)
                                .font(TZFont.mono(12, weight: .medium))
                                .onSubmit {
                                    Task { _ = await appState.redeemVipCode() }
                                }
                            Button(appState.isRedeemingVipCode ? "兑换中…" : "立即兑换") {
                                Task { _ = await appState.redeemVipCode() }
                            }
                            .buttonStyle(TZAccentButtonStyle(compact: true, capsule: true))
                            .disabled(appState.isRedeemingVipCode)
                        }
                        if !appState.vipRedeemFeedback.isEmpty {
                            TZInlineFeedbackBanner(message: appState.vipRedeemFeedback, isWarning: appState.vipRedeemIsError)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(TZTheme.accentSoft.opacity(scheme == .dark ? 0.25 : 0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                modeChoiceCard(
                    selected: engineChoice == .custom,
                    icon: "key.fill",
                    iconBg: subtleCardBg,
                    iconFg: TZTheme.inkSecondary,
                    title: "使用自定义 API / 本地模型",
                    badge: nil,
                    subtitle: "\(L10n.t("brand.name"))本体免费，可自由绑定豆包 / DeepSeek / OpenAI 或离线模型"
                ) {
                    withAnimation(.easeOut(duration: 0.15)) { engineChoice = .custom }
                }
            }
            .frame(maxWidth: 500)

            Text("以后可随时在「语音/文字引擎」更改")
                .font(.system(size: 12))
                .foregroundStyle(TZTheme.inkMuted)
                .padding(.top, 14)

            Spacer(minLength: 18)

            primaryPillButton("开始使用 \(L10n.t("brand.name"))") {
                finishOnboarding()
            }
            .padding(.bottom, 6)
        }
    }

    private func modeChoiceCard(
        selected: Bool,
        icon: String,
        iconBg: Color,
        iconFg: Color,
        title: String,
        badge: String?,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(iconBg)
                        .frame(width: 40, height: 40)
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(iconFg)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 7) {
                        Text(title)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(TZTheme.inkPrimary)
                        if let badge {
                            Text(badge)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color(red: 0.98, green: 0.78, blue: 0.24))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color(red: 0.08, green: 0.085, blue: 0.11))
                                .clipShape(Capsule())
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(TZTheme.inkSecondary)
                }

                Spacer()

                ZStack {
                    Circle()
                        .strokeBorder(selected ? TZTheme.accent : TZTheme.inkMuted.opacity(0.35), lineWidth: selected ? 5 : 1.5)
                        .frame(width: 18, height: 18)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background(selected ? TZTheme.accentSoft.opacity(scheme == .dark ? 0.30 : 0.55) : subtleCardBg)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? TZTheme.accent : subtleBorder, lineWidth: selected ? 1.5 : 0.9)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func finishOnboarding() {
        appState.completeOnboarding()
        if engineChoice == .custom {
            appState.openCustomEngineSetup()
        } else {
            if let user = appState.cloudUser, user.effectiveTrial.isUsable {
                appState.setUseOfficialCloudTrial(true)
                appState.selectedTab = .home
            } else {
                appState.enginePanelTargetMode = .official
                appState.selectedTab = .engines
            }
        }
    }

    private var keySymbol: String {
        switch appState.triggerKey {
        case .leftCommand, .rightCommand: return "⌘"
        case .leftOption, .rightOption: return "⌥"
        case .fnKey: return "Fn"
        case .leftControl, .rightControl: return "⌃"
        case .leftShift, .rightShift: return "⇧"
        default: return "⌥"
        }
    }

    private var keyShortName: String {
        switch appState.triggerKey {
        case .leftCommand, .rightCommand: return "command"
        case .leftOption, .rightOption: return "option"
        case .fnKey: return "fn"
        case .leftControl, .rightControl: return "control"
        case .leftShift, .rightShift: return "shift"
        default: return "option"
        }
    }
}
