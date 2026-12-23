import Foundation

/// Per-app volume/mute setting. Volume is 0...1; boost above 100% is out of MVP scope.
public struct AppVolumeSetting: Codable, Equatable {
    public var volume: Double
    public var muted: Bool

    public static let `default` = AppVolumeSetting(volume: 1, muted: false)

    public var isDefault: Bool {
        abs(volume - 1) < 0.0001 && !muted
    }

    public init(volume: Double, muted: Bool) {
        self.volume = min(max(volume, 0), 1)
        self.muted = muted
    }

    /// Effective linear gain applied to samples.
    public var effectiveGain: Float {
        muted ? 0 : Float(volume)
    }
}

/// Persists per-app settings in UserDefaults keyed by bundle identifier.
/// Only non-default settings are stored, so an app at 100% + unmuted is never persisted
/// and is therefore never tapped.
public final class VolumeStore {
    private let defaults: UserDefaults
    private let key: String
    private var settings: [String: AppVolumeSetting]

    public init(
        defaults: UserDefaults = .standard,
        key: String = "dev.nugra.minimix.appVolumes"
    ) {
        self.defaults = defaults
        self.key = key
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: AppVolumeSetting].self, from: data) {
            self.settings = decoded
        } else {
            self.settings = [:]
        }
    }

    public func setting(for bundleID: String) -> AppVolumeSetting {
        settings[bundleID] ?? .default
    }

    public func set(_ setting: AppVolumeSetting, for bundleID: String) {
        if setting.isDefault {
            settings.removeValue(forKey: bundleID)
        } else {
            settings[bundleID] = setting
        }
        save()
    }

    public func remove(for bundleID: String) {
        settings.removeValue(forKey: bundleID)
        save()
    }

    public func resetAll() {
        settings.removeAll()
        save()
    }

    public var managedBundleIDs: Set<String> {
        Set(settings.keys)
    }

    private func save() {
        if settings.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: key)
        }
    }
}
