import CoreAudio
import Foundation

/// Identifies and removes leftover MiniMix aggregate devices.
///
/// MiniMix names every aggregate device it creates with the `MiniMix-` prefix.
/// A normal quit tears the device down through `PerAppAudioController.deactivate`;
/// if the process is killed or crashes before that, a device published to the
/// system can outlive it. `cleanupOrphanedDevices()` sweeps those at launch.
///
/// Caveat: MiniMix creates its aggregate devices with
/// `kAudioAggregateDeviceIsPrivateKey = true`, and private aggregate devices are
/// not guaranteed to be listed by `kAudioHardwarePropertyDevices` (they are
/// private to the creating process and normally disappear with it). This sweep
/// therefore only sees devices the HAL actually reports; it is a safety net for
/// stale/non-private `MiniMix-*` devices rather than a guarantee that every
/// abandoned device is visible.
public enum OrphanCleanup {
    /// Prefix shared by every aggregate device MiniMix creates.
    public static let deviceNamePrefix = "MiniMix-"

    /// Whether a device name belongs to MiniMix. Case-sensitive and requires
    /// the trailing dash: `"MiniMix-abc"` is ours, `"MiniMix"`, `"miniMix-x"`
    /// and `""` are not.
    public static func isOrphanDeviceName(_ name: String) -> Bool {
        name.hasPrefix(deviceNamePrefix)
    }

    /// Enumerates all Core Audio devices (`kAudioHardwarePropertyDevices`),
    /// reads each device's name (`kAudioObjectPropertyName`, global scope, main
    /// element), and destroys every device whose name starts with `MiniMix-`
    /// via `AudioHardwareDestroyAggregateDevice`.
    ///
    /// Never throws; per-device errors are ignored. Devices that are not
    /// aggregate devices simply fail to destroy and are skipped.
    ///
    /// - Returns: The number of devices successfully destroyed.
    @discardableResult
    public static func cleanupOrphanedDevices() -> Int {
        var destroyed = 0
        for deviceID in TapSupport.allDeviceIDs() {
            guard let name = TapSupport.deviceName(for: deviceID),
                  isOrphanDeviceName(name) else {
                continue
            }
            if AudioHardwareDestroyAggregateDevice(deviceID) == noErr {
                destroyed += 1
            }
        }
        return destroyed
    }
}
