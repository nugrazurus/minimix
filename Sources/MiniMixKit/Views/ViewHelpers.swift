import AppKit
import SwiftUI

// MARK: - Value helpers

/// Clamps a `Double` to the unit range `0...1`.
func clamp01(_ value: Double) -> Double {
    min(max(value, 0), 1)
}

/// Clamps a `Float` to the unit range `0...1`.
func clamp01(_ value: Float) -> Float {
    min(max(value, 0), 1)
}

/// Formats a unit value (`0...1`) as a whole-number percentage, e.g. `"72%"`.
func percentText(_ value: Double) -> String {
    "\(Int((clamp01(value) * 100).rounded()))%"
}

// MARK: - Liquid Glass surfaces (macOS 26+)

extension View {
    /// Rounded Liquid Glass card surface shared by rows, the permission card, and the
    /// karaoke section. `interactive` adds the touch/pointer response liquid.
    func glassCard(cornerRadius: CGFloat = 18, interactive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }
}

// MARK: - Small shared views

/// Monospaced percentage readout. Hidden from accessibility because the paired slider
/// already exposes the same value.
struct PercentText: View {
    let value: Double
    var isDimmed: Bool = false

    var body: some View {
        Text(percentText(value))
            .font(.caption.monospacedDigit())
            .foregroundStyle(isDimmed ? Color.secondary : Color.primary)
            .accessibilityHidden(true)
    }
}

/// Caption row pairing an SF Symbol with wrapping supporting text.
struct NoteLabel: View {
    let systemImage: String
    let text: String
    var iconColor: Color = .secondary
    var textColor: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: systemImage)
                .font(.caption)
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption)
                .foregroundStyle(textColor)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Compact borderless icon button used for the mute toggles.
struct IconToggleButton: View {
    let systemImage: String
    let label: String
    let help: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 22, height: 22)
                .contentShape(Circle())
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .tint(tint)
        .foregroundStyle(tint)
        .help(help)
        .accessibilityLabel(Text(label))
    }
}

// MARK: - Device picker

/// A selectable entry in a device picker.
struct DeviceOption: Identifiable, Equatable {
    let id: String
    let name: String
}

/// Menu-style picker for audio devices.
///
/// `selectedUID` may be `nil` or refer to a device that is no longer present; in both cases
/// the picker displays `fallbackTitle` ("System default") until the user picks a real device.
/// Choosing a device calls `onSelect` with its UID; there is no callback for the fallback.
struct DevicePicker: View {
    let label: String
    let accessibilityLabel: String
    let fallbackTitle: String
    let options: [DeviceOption]
    let selectedUID: String?
    let maxWidth: CGFloat
    let onSelect: (String) -> Void

    init(
        label: String,
        accessibilityLabel: String,
        fallbackTitle: String = "System default",
        options: [DeviceOption],
        selectedUID: String?,
        maxWidth: CGFloat = 200,
        onSelect: @escaping (String) -> Void
    ) {
        self.label = label
        self.accessibilityLabel = accessibilityLabel
        self.fallbackTitle = fallbackTitle
        self.options = options
        self.selectedUID = selectedUID
        self.maxWidth = maxWidth
        self.onSelect = onSelect
    }

    private var hasMatchingOption: Bool {
        guard let selectedUID else { return false }
        return options.contains { $0.id == selectedUID }
    }

    private var selection: Binding<String?> {
        Binding(
            get: { hasMatchingOption ? selectedUID : nil },
            set: { newValue in
                guard let newValue, newValue != selectedUID else { return }
                onSelect(newValue)
            }
        )
    }

    var body: some View {
        Picker(label, selection: selection) {
            if !hasMatchingOption {
                Text(fallbackTitle)
                    .tag(String?.none)
            }
            ForEach(options) { option in
                Text(option.name)
                    .tag(String?.some(option.id))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .controlSize(.small)
        .frame(maxWidth: maxWidth, alignment: .trailing)
        .accessibilityLabel(Text(accessibilityLabel))
    }
}
