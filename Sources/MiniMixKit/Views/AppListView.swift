import SwiftUI

/// The "App volume" section: permission explainer, per-app rows, empty state, and reset.
///
/// `apps` is expected to contain only apps currently outputting sound, already resolved to
/// user-facing apps. Rows animate in and out as glass elements in a `GlassEffectContainer`.
/// The view does not scroll; the host is responsible for wrapping it in a `ScrollView` and
/// constraining the panel width.
public struct AppListView: View {
    @Namespace private var glassNamespace
    private let apps: [AudioApp]
    private let settings: [String: AppVolumeSetting]
    private let permission: AudioCapturePermissionState
    private let isEnabled: Bool
    private let onVolumeChange: (String, Double) -> Void
    private let onToggleMute: (String) -> Void
    private let onResetAll: () -> Void
    private let onAllowAudioCapture: () -> Void
    private let onOpenAudioCaptureSettings: () -> Void

    public init(
        apps: [AudioApp],
        settings: [String: AppVolumeSetting],
        permission: AudioCapturePermissionState,
        isEnabled: Bool = true,
        onVolumeChange: @escaping (String, Double) -> Void,
        onToggleMute: @escaping (String) -> Void,
        onResetAll: @escaping () -> Void,
        onAllowAudioCapture: @escaping () -> Void,
        onOpenAudioCaptureSettings: @escaping () -> Void
    ) {
        self.apps = apps
        self.settings = settings
        self.permission = permission
        self.isEnabled = isEnabled
        self.onVolumeChange = onVolumeChange
        self.onToggleMute = onToggleMute
        self.onResetAll = onResetAll
        self.onAllowAudioCapture = onAllowAudioCapture
        self.onOpenAudioCaptureSettings = onOpenAudioCaptureSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            if permission != .granted {
                PermissionCard(
                    state: permission,
                    onAllow: onAllowAudioCapture,
                    onOpenSettings: onOpenAudioCaptureSettings
                )
            }

            if sortedApps.isEmpty {
                emptyState
            } else {
                appList
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Data

    /// Playing apps first, then idle ones, alphabetically within each group.
    private var sortedApps: [AudioApp] {
        apps.sorted { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying {
                return lhs.isPlaying
            }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.bundleID < rhs.bundleID
        }
    }

    private func isManaged(_ app: AudioApp) -> Bool {
        guard let setting = settings[app.bundleID] else { return false }
        return !setting.isDefault
    }

    /// True when any visible app is managed or the settings contain a non-default entry,
    /// so "Reset all" also appears for managed apps that are temporarily not listed.
    private var hasManagedApps: Bool {
        apps.contains(where: isManaged) || settings.values.contains { !$0.isDefault }
    }

    // MARK: - Sections

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "speaker.wave.2.fill")
                .font(.subheadline)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("App volume")
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 8)
            if hasManagedApps {
                Button("Reset all", action: onResetAll)
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .font(.caption.weight(.medium))
                    .disabled(!isEnabled)
                    .help("Return every app to 100% volume and unmuted")
                    .accessibilityLabel(Text("Reset all app volumes"))
            }
        }
    }

    private var appList: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: 8) {
                ForEach(sortedApps) { app in
                    row(for: app)
                        .glassCard(cornerRadius: 16, interactive: true)
                        .glassEffectID(app.bundleID, in: glassNamespace)
                        .glassEffectTransition(.materialize)
                }
            }
        }
        .animation(.smooth(duration: 0.28), value: sortedApps.map(\.bundleID))
    }

    private func row(for app: AudioApp) -> AppRowView {
        let setting = settings[app.bundleID]
        let managed = setting.map { !$0.isDefault } ?? false
        return AppRowView(
            app: app,
            volume: setting?.volume ?? 1,
            isMuted: setting?.muted ?? false,
            isManaged: managed,
            isEnabled: isEnabled,
            onVolumeChange: { newValue in
                onVolumeChange(app.bundleID, newValue)
            },
            onToggleMute: {
                onToggleMute(app.bundleID)
            }
        )
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "waveform")
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("No apps playing audio")
                .font(.callout.weight(.medium))
            Text("Start playing something and its slider will appear here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 16)
        .glassCard()
        .accessibilityElement(children: .combine)
    }
}
