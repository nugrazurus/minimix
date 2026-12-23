import SwiftUI

/// The "Microphone / Karaoke" section: input controls, monitor toggle and output routing,
/// Bluetooth and feedback warnings, microphone-permission help, and the last error.
///
/// All controls live inside one rounded card matching the app list styling. The view does
/// not scroll; the host is responsible for wrapping it in a `ScrollView` and setting the
/// panel width.
public struct KaraokeSectionView: View {
    private let inputDevices: [MicInputDevice]
    private let selectedInputUID: String?
    private let hardwareVolume: Float?
    private let softwareGain: Double
    private let isMuted: Bool
    private let level: Float
    private let isMonitoring: Bool
    private let outputDevices: [AudioOutputDevice]
    private let selectedOutputUID: String?
    private let monitorOutputIsBluetooth: Bool
    private let lastError: String?
    private let isMicrophoneDenied: Bool
    private let onSelectInput: (String) -> Void
    private let onHardwareVolumeChange: (Double) -> Void
    private let onSoftwareGainChange: (Double) -> Void
    private let onToggleMute: () -> Void
    private let onToggleMonitor: () -> Void
    private let onSelectOutput: (String) -> Void
    private let onOpenMicrophoneSettings: () -> Void

    public init(
        inputDevices: [MicInputDevice],
        selectedInputUID: String?,
        hardwareVolume: Float?,
        softwareGain: Double,
        isMuted: Bool,
        level: Float,
        isMonitoring: Bool,
        outputDevices: [AudioOutputDevice],
        selectedOutputUID: String?,
        monitorOutputIsBluetooth: Bool,
        lastError: String?,
        isMicrophoneDenied: Bool = false,
        onSelectInput: @escaping (String) -> Void,
        onHardwareVolumeChange: @escaping (Double) -> Void,
        onSoftwareGainChange: @escaping (Double) -> Void,
        onToggleMute: @escaping () -> Void,
        onToggleMonitor: @escaping () -> Void,
        onSelectOutput: @escaping (String) -> Void,
        onOpenMicrophoneSettings: @escaping () -> Void
    ) {
        self.inputDevices = inputDevices
        self.selectedInputUID = selectedInputUID
        self.hardwareVolume = hardwareVolume
        self.softwareGain = softwareGain
        self.isMuted = isMuted
        self.level = level
        self.isMonitoring = isMonitoring
        self.outputDevices = outputDevices
        self.selectedOutputUID = selectedOutputUID
        self.monitorOutputIsBluetooth = monitorOutputIsBluetooth
        self.lastError = lastError
        self.isMicrophoneDenied = isMicrophoneDenied
        self.onSelectInput = onSelectInput
        self.onHardwareVolumeChange = onHardwareVolumeChange
        self.onSoftwareGainChange = onSoftwareGainChange
        self.onToggleMute = onToggleMute
        self.onToggleMonitor = onToggleMonitor
        self.onSelectOutput = onSelectOutput
        self.onOpenMicrophoneSettings = onOpenMicrophoneSettings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header

            VStack(alignment: .leading, spacing: 12) {
                InputSectionView(
                    inputDevices: inputDevices,
                    selectedInputUID: selectedInputUID,
                    hardwareVolume: hardwareVolume,
                    softwareGain: softwareGain,
                    isMuted: isMuted,
                    level: level,
                    isMonitoring: isMonitoring,
                    onSelectInput: onSelectInput,
                    onHardwareVolumeChange: onHardwareVolumeChange,
                    onSoftwareGainChange: onSoftwareGainChange,
                    onToggleMute: onToggleMute
                )

                Divider()

                monitorControls

                if isMicrophoneDenied {
                    microphoneDeniedRow
                }

                if let errorMessage {
                    errorRow(errorMessage)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "mic.fill")
                .font(.subheadline)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Microphone / Karaoke")
                .font(.subheadline.weight(.semibold))
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Monitor controls

    /// The toggle only reports the user's intent; the caller decides whether monitoring
    /// may actually start and feeds the real running state back through `isMonitoring`.
    private var monitorBinding: Binding<Bool> {
        Binding(
            get: { isMonitoring },
            set: { _ in onToggleMonitor() }
        )
    }

    private var monitorControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Monitor mic to output", isOn: monitorBinding)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.callout)

            if monitorOutputIsBluetooth {
                NoteLabel(
                    systemImage: "exclamationmark.triangle.fill",
                    text: "Bluetooth output adds noticeable delay to live monitoring. Wired speakers or headphones are recommended.",
                    iconColor: .orange,
                    textColor: .primary
                )
            }

            HStack(spacing: 8) {
                Text("Monitor output")
                    .font(.callout)
                Spacer(minLength: 8)
                DevicePicker(
                    label: "Monitor output",
                    accessibilityLabel: "Monitor output device",
                    options: outputDevices.map { DeviceOption(id: $0.uid, name: $0.name) },
                    selectedUID: selectedOutputUID,
                    onSelect: onSelectOutput
                )
                .disabled(outputDevices.isEmpty)
            }

            if isMonitoring {
                NoteLabel(
                    systemImage: "headphones",
                    text: "Use headphones to avoid feedback. Speaker monitoring can howl at high gain."
                )
            }
        }
    }

    // MARK: - Microphone permission and errors

    private var microphoneDeniedRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "mic.slash.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Microphone access is off")
                    .font(.caption.weight(.medium))
                Spacer(minLength: 0)
            }
            Button("Open Microphone Settings", action: onOpenMicrophoneSettings)
                .buttonStyle(.glass)
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// `lastError` with surrounding whitespace trimmed; an empty string shows nothing.
    private var errorMessage: String? {
        guard let lastError else { return nil }
        let trimmed = lastError.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
