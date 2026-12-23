import AppKit
import SwiftUI

/// One row in the per-app volume list: icon, name, volume slider with a percentage
/// readout, and a mute toggle.
///
/// The slider is always shown, even for apps MiniMix is not managing yet (those default
/// to 100% and unmuted). Managed apps that are not currently playing audio are marked
/// "Idle" and dimmed.
public struct AppRowView: View {
    private let app: AudioApp
    private let volume: Double
    private let isMuted: Bool
    private let isManaged: Bool
    private let isEnabled: Bool
    private let onVolumeChange: (Double) -> Void
    private let onToggleMute: () -> Void

    public init(
        app: AudioApp,
        volume: Double,
        isMuted: Bool,
        isManaged: Bool,
        isEnabled: Bool = true,
        onVolumeChange: @escaping (Double) -> Void,
        onToggleMute: @escaping () -> Void
    ) {
        self.app = app
        self.volume = volume
        self.isMuted = isMuted
        self.isManaged = isManaged
        self.isEnabled = isEnabled
        self.onVolumeChange = onVolumeChange
        self.onToggleMute = onToggleMute
    }

    private var clampedVolume: Double {
        clamp01(volume)
    }

    private var isIdle: Bool {
        isManaged && !app.isPlaying
    }

    private var volumeBinding: Binding<Double> {
        Binding(
            get: { clamp01(volume) },
            set: { newValue in onVolumeChange(clamp01(newValue)) }
        )
    }

    private var muteLabel: String {
        isMuted ? "Unmute \(app.name)" : "Mute \(app.name)"
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 10) {
            AppIconView(icon: app.icon, name: app.name)

            VStack(alignment: .leading, spacing: 4) {
                titleRow
                sliderRow
            }

            IconToggleButton(
                systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                label: muteLabel,
                help: muteLabel,
                tint: isMuted ? .red : .secondary,
                action: onToggleMute
            )
            .disabled(!isEnabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isIdle ? 0.65 : 1)
    }

    private var titleRow: some View {
        HStack(spacing: 6) {
            Text(app.name)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
            if isIdle {
                Text("Idle")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary.opacity(0.7), in: Capsule())
                    .fixedSize()
            }
            Spacer(minLength: 0)
        }
    }

    private var sliderRow: some View {
        HStack(spacing: 8) {
            Slider(value: volumeBinding, in: 0...1)
                .controlSize(.small)
                .disabled(!isEnabled)
                .accessibilityLabel(Text("Volume for \(app.name)"))
                .accessibilityValue(Text(percentText(clampedVolume)))
            PercentText(value: clampedVolume, isDimmed: isMuted)
                .frame(width: 40, alignment: .trailing)
        }
    }
}

/// App icon with a graceful placeholder when no icon image is available.
private struct AppIconView: View {
    let icon: NSImage?
    let name: String

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                placeholder
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.quaternary.opacity(0.8))
            if let initial {
                Text(initial)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "app.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// First character of the app name, used as a readable fallback icon.
    private var initial: String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return nil }
        return String(first).uppercased()
    }
}
