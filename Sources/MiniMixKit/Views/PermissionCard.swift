import SwiftUI

/// Explains why MiniMix needs "Screen & System Audio Recording" access and offers the
/// one explicit action that is appropriate for the current permission state.
///
/// Renders nothing once permission has been granted.
public struct PermissionCard: View {
    private let state: AudioCapturePermissionState
    private let onAllow: () -> Void
    private let onOpenSettings: () -> Void

    public init(
        state: AudioCapturePermissionState,
        onAllow: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.state = state
        self.onAllow = onAllow
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        switch state {
        case .granted:
            EmptyView()
        case .notRequested:
            card(
                symbol: "lock.shield.fill",
                tint: .accentColor,
                title: "Control app volume",
                message: "MiniMix needs \"Screen & System Audio Recording\" permission to adjust each app's sound. It never records or sends audio off this Mac.",
                buttonTitle: "Continue",
                action: onAllow
            )
        case .denied:
            card(
                symbol: "exclamationmark.triangle.fill",
                tint: .orange,
                title: "Audio access needed",
                message: "MiniMix needs \"Screen & System Audio Recording\" permission to adjust each app's sound. Open System Settings → Privacy & Security → Screen & System Audio Recording, turn MiniMix on, then try again.",
                buttonTitle: "Open System Settings",
                action: onOpenSettings
            )
        }
    }

    private func card(
        symbol: String,
        tint: Color,
        title: String,
        message: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(buttonTitle, action: action)
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }
}
