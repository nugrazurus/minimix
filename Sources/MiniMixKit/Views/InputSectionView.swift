import SwiftUI

/// Microphone input picker, hardware/software level controls, mute toggle, and live
/// input level meter.
///
/// This view renders only the controls (no card background). `KaraokeSectionView` embeds
/// it inside its card; a host that uses it standalone should supply its own card.
public struct InputSectionView: View {
    private let inputDevices: [MicInputDevice]
    private let selectedInputUID: String?
    private let hardwareVolume: Float?
    private let softwareGain: Double
    private let isMuted: Bool
    private let level: Float
    private let isMonitoring: Bool
    private let onSelectInput: (String) -> Void
    private let onHardwareVolumeChange: (Double) -> Void
    private let onSoftwareGainChange: (Double) -> Void
    private let onToggleMute: () -> Void

    public init(
        inputDevices: [MicInputDevice],
        selectedInputUID: String?,
        hardwareVolume: Float?,
        softwareGain: Double,
        isMuted: Bool,
        level: Float,
        isMonitoring: Bool,
        onSelectInput: @escaping (String) -> Void,
        onHardwareVolumeChange: @escaping (Double) -> Void,
        onSoftwareGainChange: @escaping (Double) -> Void,
        onToggleMute: @escaping () -> Void
    ) {
        self.inputDevices = inputDevices
        self.selectedInputUID = selectedInputUID
        self.hardwareVolume = hardwareVolume
        self.softwareGain = softwareGain
        self.isMuted = isMuted
        self.level = level
        self.isMonitoring = isMonitoring
        self.onSelectInput = onSelectInput
        self.onHardwareVolumeChange = onHardwareVolumeChange
        self.onSoftwareGainChange = onSoftwareGainChange
        self.onToggleMute = onToggleMute
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            inputRow

            if let hardwareVolume {
                hardwareVolumeRow(hardwareVolume)
            }

            softwareGainRow
            levelMeterSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Rows

    private var inputRow: some View {
        HStack(spacing: 8) {
            Text("Input")
                .font(.callout)
            Spacer(minLength: 8)
            if inputDevices.isEmpty {
                Text("No microphone detected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                DevicePicker(
                    label: "Input",
                    accessibilityLabel: "Input device",
                    options: inputDevices.map { DeviceOption(id: $0.uid, name: $0.name) },
                    selectedUID: selectedInputUID,
                    onSelect: onSelectInput
                )
            }
        }
    }

    private func hardwareVolumeRow(_ rawValue: Float) -> some View {
        let current = clamp01(Double(rawValue))
        let binding = Binding<Double>(
            get: { clamp01(Double(rawValue)) },
            set: { newValue in onHardwareVolumeChange(clamp01(newValue)) }
        )
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("Input level (hardware)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                PercentText(value: current)
            }
            Slider(value: binding, in: 0...1)
                .controlSize(.small)
                .accessibilityLabel(Text("Hardware input level"))
                .accessibilityValue(Text(percentText(current)))
        }
    }

    private var softwareGainRow: some View {
        let current = clamp01(softwareGain)
        let binding = Binding<Double>(
            get: { clamp01(softwareGain) },
            set: { newValue in onSoftwareGainChange(clamp01(newValue)) }
        )
        let muteLabel = isMuted ? "Unmute microphone" : "Mute microphone"
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("Mic gain")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                PercentText(value: current, isDimmed: isMuted)
                IconToggleButton(
                    systemImage: isMuted ? "speaker.slash.fill" : "mic.fill",
                    label: muteLabel,
                    help: muteLabel,
                    tint: isMuted ? .red : .secondary,
                    action: onToggleMute
                )
            }
            Slider(value: binding, in: 0...1)
                .controlSize(.small)
                .accessibilityLabel(Text("Mic gain"))
                .accessibilityValue(Text(percentText(current)))
        }
    }

    // MARK: - Level meter

    /// The meter shows a live level only while monitoring; otherwise it rests at zero.
    private var meterLevel: Double {
        isMonitoring ? Double(clamp01(level)) : 0
    }

    private var levelMeterSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            levelMeter
            if !isMonitoring {
                Text("Enable monitoring to see levels")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var levelMeter: some View {
        let fraction = CGFloat(meterLevel)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(.quaternary.opacity(0.35))
                LinearGradient(
                    gradient: Gradient(stops: [
                        .init(color: .green, location: 0.0),
                        .init(color: .green, location: 0.45),
                        .init(color: .yellow, location: 0.75),
                        .init(color: .red, location: 1.0),
                    ]),
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: proxy.size.width, height: proxy.size.height)
                .mask(alignment: .leading) {
                    Capsule(style: .continuous)
                        .frame(width: proxy.size.width * fraction)
                }
            }
        }
        .frame(height: 8)
        .glassEffect(.regular, in: Capsule(style: .continuous))
        .animation(.linear(duration: 0.08), value: fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Microphone input level"))
        .accessibilityValue(Text(isMonitoring ? percentText(meterLevel) : "Off"))
    }
}
