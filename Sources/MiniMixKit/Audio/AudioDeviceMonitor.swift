import CoreAudio
import Foundation

/// Observes Core Audio output devices and the system default output device.
@MainActor
public final class AudioDeviceMonitor: ObservableObject {
    @Published public private(set) var outputDevices: [AudioOutputDevice] = []
    @Published public private(set) var defaultOutputUID: String? = nil
    public var onDefaultOutputChanged: ((AudioOutputDevice?) -> Void)?

    private var isRunning = false
    private var defaultOutputListener: AudioObjectPropertyListenerBlock?
    private var devicesListener: AudioObjectPropertyListenerBlock?

    public init() {}

    deinit {
        if let defaultOutputListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                defaultOutputListener
            )
        }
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
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        installDefaultOutputListener()
        installDevicesListener()
        refresh()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        removeDefaultOutputListener()
        removeDevicesListener()
    }

    public func refresh() {
        let devices = Self.readOutputDevices()
        if outputDevices != devices {
            outputDevices = devices
        }

        let newDefaultUID = Self.currentDefaultOutputUID()
        if defaultOutputUID != newDefaultUID {
            defaultOutputUID = newDefaultUID
            let device = newDefaultUID.flatMap { uid in
                devices.first { $0.uid == uid }
            }
            onDefaultOutputChanged?(device)
        }
    }

    /// Core Audio device ID for a UID (searches all devices, not only outputs). Main-actor isolated.
    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        guard let deviceIDs = allDeviceIDs() else { return nil }
        for deviceID in deviceIDs {
            if readString(deviceID, selector: kAudioDevicePropertyDeviceUID) == uid {
                return deviceID
            }
        }
        return nil
    }

    /// UID of the current default output device, or nil.
    public static func currentDefaultOutputUID() -> String? {
        guard let deviceID = defaultOutputDeviceID(), deviceID != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }
        return readString(deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    // MARK: Listeners

    private func installDefaultOutputListener() {
        guard defaultOutputListener == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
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
            defaultOutputListener = listener
        }
    }

    private func removeDefaultOutputListener() {
        guard let listener = defaultOutputListener else { return }
        defaultOutputListener = nil
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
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

    // MARK: Device enumeration

    private static func readOutputDevices() -> [AudioOutputDevice] {
        guard let deviceIDs = allDeviceIDs() else { return [] }
        var devices: [AudioOutputDevice] = []
        for deviceID in deviceIDs {
            guard !isHidden(deviceID), hasOutputStreams(deviceID) else { continue }
            guard let uid = readString(deviceID, selector: kAudioDevicePropertyDeviceUID), !uid.isEmpty else {
                continue
            }
            let rawName = readString(deviceID, selector: kAudioObjectPropertyName)
            let name = (rawName?.isEmpty == false) ? rawName! : uid
            devices.append(AudioOutputDevice(uid: uid, name: name))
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

    private static func allDeviceIDs() -> [AudioDeviceID]? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else {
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

    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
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

    private static func hasOutputStreams(_ deviceID: AudioDeviceID) -> Bool {
        var streamsAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamsSize: UInt32 = 0
        if AudioObjectGetPropertyDataSize(deviceID, &streamsAddress, 0, nil, &streamsSize) == noErr, streamsSize > 0 {
            return true
        }

        // Fallback for devices that report output channels only through stream configuration.
        var configAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var configSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &configAddress, 0, nil, &configSize) == noErr, configSize > 0 else {
            return false
        }
        let rawPointer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(configSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPointer.deallocate() }
        var dataSize = configSize
        guard AudioObjectGetPropertyData(deviceID, &configAddress, 0, nil, &dataSize, rawPointer) == noErr else {
            return false
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(rawPointer.assumingMemoryBound(to: AudioBufferList.self))
        return bufferList.contains { $0.mNumberChannels > 0 }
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
}
