import Testing
@testable import MiniMixKit

// These tests only exercise pure name matching. cleanupOrphanedDevices() is
// intentionally never called from tests: it enumerates and destroys real HAL
// devices.

@Test func orphanNamesWithMiniMixPrefixAreRecognized() {
    #expect(OrphanCleanup.isOrphanDeviceName("MiniMix-abc"))
    #expect(OrphanCleanup.isOrphanDeviceName("MiniMix-1A2B3C4D"))
    #expect(OrphanCleanup.isOrphanDeviceName("MiniMix-"))
    #expect(OrphanCleanup.isOrphanDeviceName("MiniMix-Safari-1234"))
}

@Test func nonOrphanNamesAreRejected() {
    #expect(!OrphanCleanup.isOrphanDeviceName("MacBook Speakers"))
    #expect(!OrphanCleanup.isOrphanDeviceName("miniMix-x"))
    #expect(!OrphanCleanup.isOrphanDeviceName("MiniMix"))
    #expect(!OrphanCleanup.isOrphanDeviceName(""))
    #expect(!OrphanCleanup.isOrphanDeviceName("My MiniMix-x"))
    #expect(!OrphanCleanup.isOrphanDeviceName(" MiniMix-x"))
    #expect(!OrphanCleanup.isOrphanDeviceName("MiniMix x"))
    #expect(!OrphanCleanup.isOrphanDeviceName("MiniMixer"))
}

@Test func deviceNamePrefixIsExposed() {
    #expect(OrphanCleanup.deviceNamePrefix == "MiniMix-")
    #expect(OrphanCleanup.isOrphanDeviceName(OrphanCleanup.deviceNamePrefix + "test"))
}
