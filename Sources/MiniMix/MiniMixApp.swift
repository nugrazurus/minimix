import AppKit
import SwiftUI
import MiniMixKit

@main
struct MiniMixApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        MenuBarExtra("MiniMix", systemImage: "slider.horizontal.3") {
            PanelRootView()
                .environmentObject(state)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct PanelRootView: View {
    @EnvironmentObject private var state: AppState

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppListView(
                apps: state.displayApps,
                settings: state.settings,
                permission: state.audioCapturePermission,
                isEnabled: state.audioCapturePermission == .granted,
                onVolumeChange: { bundleID, volume in state.setVolume(volume, for: bundleID) },
                onToggleMute: { bundleID in state.toggleMute(for: bundleID) },
                onResetAll: { state.resetAll() },
                onAllowAudioCapture: { state.requestAudioCaptureAccess() },
                onOpenAudioCaptureSettings: { state.openAudioCaptureSettings() }
            )

            if let message = state.audioErrorMessage, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                inlineError(message)
            }

            KaraokeSectionView(
                inputDevices: state.inputDevices,
                selectedInputUID: state.effectiveInputUID,
                hardwareVolume: state.hardwareVolume,
                softwareGain: state.softwareGain,
                isMuted: state.isMicMuted,
                level: state.micLevel,
                isMonitoring: state.isMonitoring,
                outputDevices: state.outputDevices,
                selectedOutputUID: state.effectiveMonitorOutputUID,
                monitorOutputIsBluetooth: state.monitorOutputIsBluetooth,
                lastError: state.micErrorMessage,
                isMicrophoneDenied: state.isMicrophoneDenied,
                onSelectInput: { state.selectInput($0) },
                onHardwareVolumeChange: { state.setHardwareVolume($0) },
                onSoftwareGainChange: { state.setSoftwareGain($0) },
                onToggleMute: { state.toggleMicMute() },
                onToggleMonitor: { state.toggleMonitor() },
                onSelectOutput: { state.selectMonitorOutput($0) },
                onOpenMicrophoneSettings: { state.openMicrophoneSettings() }
            )
        }
        .padding(14)
    }

    private func inlineError(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.displayApps.count > 6 {
                ScrollView {
                    content
                }
                .frame(height: 560)
            } else {
                content
            }

            Divider()

            HStack {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("MiniMix")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.glass)
                .keyboardShortcut("q")
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 380)
        .onAppear { state.start() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            state.shutdown()
        }
    }
}
