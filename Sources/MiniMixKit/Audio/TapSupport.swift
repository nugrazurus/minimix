import CoreAudio
import Foundation

/// Small, allocation-friendly helpers around the Core Audio HAL object API.
/// Internal to `MiniMixKit`; `PerAppAudioController` and `OrphanCleanup` are the
/// only callers.
enum TapSupport {
    /// Default sample rate used when the aggregate's input format cannot be read.
    static let fallbackSampleRate: Double = 48_000

    // MARK: - Property plumbing

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    // MARK: - Device enumeration

    /// All devices currently known to the HAL (`kAudioHardwarePropertyDevices`).
    static func allDeviceIDs() -> [AudioObjectID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioObjectID>.size) else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var ids = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: count)
        var dataSize = size
        let status = ids.withUnsafeMutableBufferPointer { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(system, &addr, 0, nil, &dataSize, base)
        }
        guard status == noErr else { return [] }
        return Array(ids.prefix(Int(dataSize) / MemoryLayout<AudioObjectID>.size))
    }

    // MARK: - String properties

    /// Reads a CFString property (`kAudioObjectPropertyName`,
    /// `kAudioDevicePropertyDeviceUID`) and returns it as a Swift `String`.
    static func stringProperty(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> String? {
        var addr = address(selector, scope: scope, element: element)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        // Core Audio follows the Copy rule for CFString properties: we own the
        // returned reference.
        return value.takeRetainedValue() as String
    }

    /// Human-readable name of any audio object (`kAudioObjectPropertyName`).
    static func deviceName(for objectID: AudioObjectID) -> String? {
        stringProperty(objectID: objectID, selector: kAudioObjectPropertyName)
    }

    /// Hardware UID of a device (`kAudioDevicePropertyDeviceUID`).
    static func deviceUID(for objectID: AudioObjectID) -> String? {
        stringProperty(objectID: objectID, selector: kAudioDevicePropertyDeviceUID)
    }

    // MARK: - Device lookup

    /// Resolves a device's `AudioObjectID` from its UID by walking
    /// `kAudioHardwarePropertyDevices`. Returns `nil` if no device matches.
    static func deviceID(forUID uid: String) -> AudioObjectID? {
        for device in allDeviceIDs() {
            if deviceUID(for: device) == uid {
                return device
            }
        }
        return nil
    }

    /// Number of streams a device exposes in the given scope.
    static func streamCount(deviceID: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var addr = address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr else {
            return 0
        }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    /// Whether the device has at least one stream in the given scope.
    static func hasStreams(deviceID: AudioObjectID, scope: AudioObjectPropertyScope) -> Bool {
        streamCount(deviceID: deviceID, scope: scope) > 0
    }

    // MARK: - Formats

    /// Reads an `AudioStreamBasicDescription` property from an object.
    static func streamDescription(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioStreamBasicDescription? {
        var addr = address(selector, scope: scope, element: element)
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(objectID, &addr, 0, nil, &size, &asbd)
        guard status == noErr, size >= UInt32(MemoryLayout<AudioStreamBasicDescription>.size) else {
            return nil
        }
        return asbd
    }

    /// Best-effort sample rate of the audio arriving on a device's input
    /// streams (for an aggregate device, that is the tap stream).
    ///
    /// Tries, in order:
    /// 1. Each input stream's `kAudioStreamPropertyVirtualFormat`.
    /// 2. The deprecated device-level `kAudioDevicePropertyStreamFormat`
    ///    (input scope, main element), which is what the original design used.
    /// 3. The device's `kAudioDevicePropertyNominalSampleRate`.
    static func inputSampleRate(deviceID: AudioObjectID) -> Double? {
        // 1. Per-stream virtual format.
        var streamAddr = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        if AudioObjectGetPropertyDataSize(deviceID, &streamAddr, 0, nil, &size) == noErr,
           size >= UInt32(MemoryLayout<AudioStreamID>.size) {
            let count = Int(size) / MemoryLayout<AudioStreamID>.size
            var streams = [AudioStreamID](repeating: AudioStreamID(kAudioObjectUnknown), count: count)
            var dataSize = size
            let status = streams.withUnsafeMutableBufferPointer { buffer -> OSStatus in
                guard let base = buffer.baseAddress else { return kAudioHardwareUnspecifiedError }
                return AudioObjectGetPropertyData(deviceID, &streamAddr, 0, nil, &dataSize, base)
            }
            if status == noErr {
                for stream in streams {
                    if let asbd = streamDescription(
                        objectID: stream,
                        selector: kAudioStreamPropertyVirtualFormat
                    ), asbd.mSampleRate.isFinite, asbd.mSampleRate > 0 {
                        return asbd.mSampleRate
                    }
                }
            }
        }
        // 2. Device-level stream format (input scope, main element).
        if let asbd = streamDescription(
            objectID: deviceID,
            selector: kAudioDevicePropertyStreamFormat,
            scope: kAudioObjectPropertyScopeInput,
            element: kAudioObjectPropertyElementMain
        ), asbd.mSampleRate.isFinite, asbd.mSampleRate > 0 {
            return asbd.mSampleRate
        }
        // 3. Nominal sample rate.
        var nominalAddr = address(kAudioDevicePropertyNominalSampleRate)
        var nominalRate: Float64 = 0
        var nominalSize = UInt32(MemoryLayout<Float64>.size)
        if AudioObjectGetPropertyData(deviceID, &nominalAddr, 0, nil, &nominalSize, &nominalRate) == noErr,
           nominalRate.isFinite, nominalRate > 0 {
            return nominalRate
        }
        return nil
    }
}
