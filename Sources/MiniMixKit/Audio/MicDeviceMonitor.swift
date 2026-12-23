import Combine
import CoreAudio
import Foundation

/// Observes Core Audio input devices and the system default input device.
///
/// Enumeration only reads Core Audio properties; it never creates an IOProc, an
/// `AVAudioEngine`, or asks for microphone TCC permission. No audio capture starts
/// until `MicMonitorController` is explicitly started after authorization.
@MainActor
public final class MicDeviceMonitor: ObservableObject {
    @Published public private(set) var inputDevices: [MicInputDevice] = []
    @Published public private(set) var defaultInputUID: String? = nil

    private var isRunning = false
    private var devicesListener: AudioObjectPropertyListenerBlock?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?

    public init() {}

    deinit {
        if let devicesListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                devicesListener
            )
        }
        if let defaultInputListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                defaultInputListener
            )
        }
    }

    // MARK: - Lifecycle

    /// Installs Core Audio listeners and loads the current device list. Safe to call repeatedly.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        installDevicesListener()
        installDefaultInputListener()
        refresh()
    }

    /// Removes Core Audio listeners. Safe to call repeatedly.
    public func stop() {
        guard isRunning else { return }
        isRunning = false
        removeDevicesListener()
        removeDefaultInputListener()
    }

    /// Re-reads input devices and the default input device from Core Audio.
    public func refresh() {
        let devices = Self.readInputDevices()
        if inputDevices != devices {
            inputDevices = devices
        }
        let newDefaultUID = Self.currentDefaultInputUID()
        if defaultInputUID != newDefaultUID {
            defaultInputUID = newDefaultUID
        }
    }

    // MARK: - Hardware volume

    /// Current hardware input volume (0...1) for a device, or nil when the device has no settable/readable input volume.
    public func hardwareVolume(for uid: String) -> Float? {
        guard let deviceID = Self.deviceID(forUID: uid) else { return nil }
        guard let element = Self.volumeElement(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput, requirement: .readable) else {
            return nil
        }
        return Self.readVolumeScalar(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput, element: element)
    }

    /// Sets hardware input volume (0...1). Returns true on success, false when unsupported/failed.
    @discardableResult
    public func setHardwareVolume(_ volume: Float, for uid: String) -> Bool {
        guard let deviceID = Self.deviceID(forUID: uid) else { return false }
        guard let element = Self.volumeElement(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput, requirement: .settable) else {
            return false
        }
        let clamped = MicMonitorMath.clampGain(volume)
        var address = Self.volumeAddress(scope: kAudioObjectPropertyScopeInput, element: element)
        var value = Float32(clamped)
        let status = AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<Float32>.size),
            &value
        )
        return status == noErr
    }

    // MARK: - Device lookup

    /// Core Audio device ID for a UID (all devices). Main-actor isolated.
    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty, let deviceIDs = allDeviceIDs() else { return nil }
        for deviceID in deviceIDs where readString(deviceID, selector: kAudioDevicePropertyDeviceUID) == uid {
            return deviceID
        }
        return nil
    }

    // MARK: - Listeners

    private func installDevicesListener() {
        guard devicesListener == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.refresh()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            listener
        )
        if status == noErr {
            devicesListener = listener
        }
    }

    private func removeDevicesListener() {
        guard let listener = devicesListener else { return }
        devicesListener = nil
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            listener
        )
    }

    private func installDefaultInputListener() {
        guard defaultInputListener == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.refresh()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            listener
        )
        if status == noErr {
            defaultInputListener = listener
        }
    }

    private func removeDefaultInputListener() {
        guard let listener = defaultInputListener else { return }
        defaultInputListener = nil
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            DispatchQueue.main,
            listener
        )
    }

    // MARK: - Device enumeration

    private static func readInputDevices() -> [MicInputDevice] {
        guard let deviceIDs = allDeviceIDs() else { return [] }
        var devices: [MicInputDevice] = []
        for deviceID in deviceIDs {
            guard !isHidden(deviceID) else { continue }
            guard hasInputStreams(deviceID) || inputChannelCount(deviceID) > 0 else { continue }
            guard let uid = readString(deviceID, selector: kAudioDevicePropertyDeviceUID), !uid.isEmpty else {
                continue
            }
            let rawName = readString(deviceID, selector: kAudioObjectPropertyName)
            let name = (rawName?.isEmpty == false) ? rawName! : uid
            let hasVolume = volumeElement(
                deviceID: deviceID,
                scope: kAudioObjectPropertyScopeInput,
                requirement: .usable
            ) != nil
            devices.append(MicInputDevice(uid: uid, name: name, hasHardwareVolume: hasVolume))
        }
        devices.sort { lhs, rhs in
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if order != .orderedSame {
                return order == .orderedAscending
            }
            return lhs.uid < rhs.uid
        }
        return devices
    }

    private static func currentDefaultInputUID() -> String? {
        guard let deviceID = defaultInputDeviceID(), deviceID != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }
        return readString(deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    private static func allDeviceIDs() -> [AudioDeviceID]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size
        ) == noErr else {
            return nil
        }
        let capacity = Int(size) / MemoryLayout<AudioDeviceID>.size
        guard capacity > 0 else { return [] }

        var deviceIDs = [AudioDeviceID](repeating: 0, count: capacity)
        var dataSize = size
        let status = deviceIDs.withUnsafeMutableBufferPointer { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return kAudio_ParamError }
            return AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize,
                base
            )
        }
        guard status == noErr else { return nil }
        let count = min(capacity, Int(dataSize) / MemoryLayout<AudioDeviceID>.size)
        return Array(deviceIDs.prefix(count))
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : nil
    }

    private static func isHidden(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyIsHidden,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        return status == noErr && value != 0
    }

    /// True when the device exposes at least one stream on the input scope.
    private static func hasInputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr else {
            return false
        }
        return size >= UInt32(MemoryLayout<AudioStreamID>.size)
    }

    /// Total number of input channels reported through the stream configuration.
    private static func inputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }
        var dataSize = size
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPointer) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawPointer.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func readString(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    // MARK: - Volume scalar helpers

    private enum VolumeRequirement {
        /// Property is readable (a get succeeds).
        case readable
        /// Property exists and the HAL reports it as settable.
        case settable
        /// Property exists and is either readable or settable; used for `hasHardwareVolume`.
        case usable
    }

    private static func volumeAddress(
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeScalar,
            mScope: scope,
            mElement: element
        )
    }

    /// Resolves the element that carries the device's volume scalar: the main element
    /// first, otherwise the first channel element (1...N) that satisfies the requirement.
    private static func volumeElement(
        deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope,
        requirement: VolumeRequirement
    ) -> AudioObjectPropertyElement? {
        if satisfies(deviceID, scope: scope, element: kAudioObjectPropertyElementMain, requirement: requirement) {
            return kAudioObjectPropertyElementMain
        }
        let channels = channelCount(deviceID: deviceID, scope: scope)
        guard channels > 0 else { return nil }
        for channel in 1...channels {
            let element = AudioObjectPropertyElement(channel)
            if satisfies(deviceID, scope: scope, element: element, requirement: requirement) {
                return element
            }
        }
        return nil
    }

    private static func satisfies(
        _ deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement,
        requirement: VolumeRequirement
    ) -> Bool {
        var address = volumeAddress(scope: scope, element: element)
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        switch requirement {
        case .readable:
            return canReadVolumeScalar(deviceID, scope: scope, element: element)
        case .settable:
            return isVolumeScalarSettable(deviceID, scope: scope, element: element)
        case .usable:
            return isVolumeScalarSettable(deviceID, scope: scope, element: element)
                || canReadVolumeScalar(deviceID, scope: scope, element: element)
        }
    }

    private static func isVolumeScalarSettable(
        _ deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var address = volumeAddress(scope: scope, element: element)
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &address, &settable) == noErr else { return false }
        return settable.boolValue
    }

    private static func canReadVolumeScalar(
        _ deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Bool {
        readVolumeScalar(deviceID: deviceID, scope: scope, element: element) != nil
    }

    private static func readVolumeScalar(
        deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Float? {
        var address = volumeAddress(scope: scope, element: element)
        var value = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value)
        guard status == noErr, size == UInt32(MemoryLayout<Float32>.size) else { return nil }
        guard value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    /// Channel count for a scope from `kAudioDevicePropertyStreamConfiguration`.
    private static func channelCount(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
            return 0
        }
        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }
        var dataSize = size
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, rawPointer) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawPointer.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
