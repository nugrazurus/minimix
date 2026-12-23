import Foundation
import Testing
@testable import MiniMixKit

@Suite("VolumeStore")
struct VolumeStoreTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "MiniMixTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suiteName)!, suiteName)
    }

    @Test func defaultIsNotManaged() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VolumeStore(defaults: defaults)
        #expect(store.setting(for: "com.example.app") == .default)
        #expect(store.managedBundleIDs.isEmpty)
    }

    @Test func settingRoundTripAndPersistence() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VolumeStore(defaults: defaults)
        store.set(AppVolumeSetting(volume: 0.3, muted: true), for: "com.example.music")
        #expect(store.setting(for: "com.example.music") == AppVolumeSetting(volume: 0.3, muted: true))
        #expect(store.managedBundleIDs == ["com.example.music"])

        let reloaded = VolumeStore(defaults: defaults)
        #expect(reloaded.setting(for: "com.example.music") == AppVolumeSetting(volume: 0.3, muted: true))
        #expect(reloaded.managedBundleIDs == ["com.example.music"])
    }

    @Test func returningToDefaultRemovesEntry() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VolumeStore(defaults: defaults)
        store.set(AppVolumeSetting(volume: 0.5, muted: false), for: "com.example.app")
        store.set(.default, for: "com.example.app")
        #expect(store.setting(for: "com.example.app") == .default)
        #expect(!store.managedBundleIDs.contains("com.example.app"))
        #expect(VolumeStore(defaults: defaults).managedBundleIDs.isEmpty)
    }

    @Test func resetAllClearsPersistedState() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VolumeStore(defaults: defaults)
        store.set(AppVolumeSetting(volume: 0.2, muted: false), for: "a")
        store.set(AppVolumeSetting(volume: 0.4, muted: true), for: "b")
        store.resetAll()
        #expect(store.managedBundleIDs.isEmpty)
        #expect(VolumeStore(defaults: defaults).managedBundleIDs.isEmpty)
    }

    @Test func volumeIsClamped() {
        #expect(AppVolumeSetting(volume: -1, muted: false).volume == 0)
        #expect(AppVolumeSetting(volume: 2, muted: false).volume == 1)
        #expect(AppVolumeSetting(volume: 0.25, muted: true).effectiveGain == 0)
        #expect(abs(AppVolumeSetting(volume: 0.25, muted: false).effectiveGain - 0.25) < 0.0001)
    }
}
