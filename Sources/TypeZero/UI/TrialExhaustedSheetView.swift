import SwiftUI
import AppKit

// MARK: - 1-Month Free Trial Graduation & BYOK Handover Sheet

struct TrialExhaustedSheetView: View {
    @ObservedObject var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private var isExpired: Bool {
        appState.activeCloudTrial?.isExpired == true
    }

    private var formattedChars: String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: appState.totalCharactersDictated)) ?? "\(appState.totalCharactersDictated)"
    }

    private var formattedHoursSaved: String {
        let hrs = appState.estimatedTimeSavedHours
        if hrs < 0.1 {
            let mins = max(1, Int((hrs * 60.0).rounded()))
            return "\(mins) \(L10n.t("unit.minutes"))"
        }
        return String(format: "%.1f %@", hrs, L10n.t("unit.hours"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header
            HStack(spacing: 12) {
                TZBrandEmblemView(size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isExpired ? L10n.t("trial.ended.expiredTitle") : L10n.t("trial.ended.quotaTitle"))
                        .font(TZFont.title(18))
                        .foregroundStyle(TZTheme.inkPrimary)
                    Text(L10n.t("trial.ended.subtitle"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
                Spacer()
            }

            // Achievement Stats Strip
            HStack(spacing: 10) {
                achievementTile(value: formattedChars, unit: L10n.t("unit.chars"), label: L10n.t("trial.stat.chars"), tint: TZTheme.accent)
                achievementTile(value: formattedHoursSaved, unit: "", label: L10n.t("trial.stat.timeSaved"), tint: TZTheme.emerald)
                achievementTile(value: "\(appState.history.count)", unit: L10n.t("unit.sessions"), label: L10n.t("trial.stat.sessions"), tint: TZTheme.cyan)
            }

            // Value & Transparent Cost Card
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TZTheme.accent)
                    Text(L10n.t("trial.howToContinue.title"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(TZTheme.inkPrimary)
                }
                Text(L10n.t("trial.howToContinue.body"))
                    .font(.system(size: 12))
                    .foregroundStyle(TZTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2.5)
            }
            .padding(14)
            .background(TZTheme.accentSoft.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(TZTheme.accent.opacity(0.24), lineWidth: 1)
            )

            // Primary & Secondary Conversion Actions
            VStack(spacing: 9) {
                Button {
                    appState.showTrialExhaustedSheet = false
                    appState.enginePanelTargetMode = .official
                    appState.selectedTab = .engines
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "gift.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(L10n.t("trial.action.reapplyOrRedeem"))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TZPrimaryButtonStyle(compact: false, capsule: true))

                HStack(spacing: 9) {
                    Button {
                        appState.openCustomEngineSetup()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "key.fill")
                                .font(.system(size: 11.5))
                            Text(L10n.t("trial.action.bindKey"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: false))

                    Button {
                        appState.switchToLocalOfflineEngine()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "cpu.fill")
                                .font(.system(size: 11.5))
                            Text(L10n.t("trial.action.offline"))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(TZSecondaryButtonStyle(compact: false))
                }
            }

            // Footer utility row
            HStack {
                Button(L10n.t("trial.action.guide")) {
                    NSWorkspace.shared.open(CloudAuthClient.byokGuideURL)
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(TZTheme.accent)
                .buttonStyle(.plain)

                Spacer()

                Button(L10n.t("trial.action.later")) {
                    appState.showTrialExhaustedSheet = false
                    dismiss()
                }
                .font(.system(size: 11.5))
                .foregroundStyle(TZTheme.inkMuted)
                .buttonStyle(.plain)
            }
        }
        .padding(24)
        .frame(width: 540)
        .background(TZTheme.canvasBg)
        .preferredColorScheme(appState.llmConfig.appearance.colorScheme)
    }

    private func achievementTile(value: String, unit: String, label: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(TZFont.metric(22))
                    .foregroundStyle(tint)
                if !unit.isEmpty {
                    Text(unit)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TZTheme.inkSecondary)
                }
            }
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(TZTheme.inkMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(TZTheme.cardElevated)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(TZTheme.cardBorder, lineWidth: 1)
        )
    }
}
