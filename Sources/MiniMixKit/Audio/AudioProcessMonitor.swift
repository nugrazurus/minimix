import AppKit
import CoreAudio
import Foundation

// MARK: - Process snapshots & grouping

/// A point-in-time view of a single Core Audio process object.
public struct ProcessSnapshot: Equatable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    public let bundleID: String
    public let isRunningOutput: Bool

    public init(objectID: AudioObjectID, pid: pid_t, bundleID: String, isRunningOutput: Bool) {
        self.objectID = objectID
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningOutput = isRunningOutput
    }
}

/// Pure grouping logic that folds Core Audio process objects into per-bundle apps.
public enum AppGrouping {
    public struct Group: Equatable {
        public let bundleID: String
        public let processObjectIDs: [AudioObjectID]
        public let isPlaying: Bool

        public init(bundleID: String, processObjectIDs: [AudioObjectID], isPlaying: Bool) {
            self.bundleID = bundleID
            self.processObjectIDs = processObjectIDs
            self.isPlaying = isPlaying
        }
    }

    /// Groups snapshots by bundleID. Drops entries with empty bundleID. processObjectIDs sorted ascending and unique. isPlaying = true if ANY of the bundle's processes is running output. Result sorted by bundleID ascending.
    public static func groups(from snapshots: [ProcessSnapshot]) -> [Group] {
        struct Accumulator {
            var objectIDs: Set<AudioObjectID> = []
            var isPlaying = false
        }

        var byBundle: [String: Accumulator] = [:]
        for snapshot in snapshots {
            guard !snapshot.bundleID.isEmpty else { continue }
            var accumulator = byBundle[snapshot.bundleID] ?? Accumulator()
            accumulator.objectIDs.insert(snapshot.objectID)
            accumulator.isPlaying = accumulator.isPlaying || snapshot.isRunningOutput
            byBundle[snapshot.bundleID] = accumulator
        }

        return byBundle.keys.sorted().compactMap { bundleID in
            guard let accumulator = byBundle[bundleID] else { return nil }
            return Group(
                bundleID: bundleID,
                processObjectIDs: accumulator.objectIDs.sorted(),
                isPlaying: accumulator.isPlaying
            )
        }
    }
}

// MARK: - Monitor

/// Observes Core Audio process objects and publishes the apps that own them.
@MainActor
public final class AudioProcessMonitor: ObservableObject {
    @Published public private(set) var apps: [AudioApp] = []

    private var isRunning = false
    private var timer: Timer?
    private var systemListener: AudioObjectPropertyListenerBlock?
    private var processListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]

    public init() {}

    deinit {
        timer?.invalidate()
        if let systemListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                DispatchQueue.main,
                systemListener
            )
        }
        for (objectID, listener) in processListeners {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(objectID, &address, DispatchQueue.main, listener)
        }
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        installSystemListener()
        startTimer()
        refresh()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        timer?.invalidate()
        timer = nil
        removeSystemListener()
        removeAllProcessListeners()
    }

    public func refresh() {
        let snapshots = Self.snapshotProcesses()
        let groups = AppGrouping.groups(from: snapshots)

        var pidByBundle: [String: pid_t] = [:]
        for snapshot in snapshots where pidByBundle[snapshot.bundleID] == nil {
            pidByBundle[snapshot.bundleID] = snapshot.pid
        }

        var infoCache: [String: (name: String, icon: NSImage?)] = [:]
        let newApps: [AudioApp] = groups.map { group in
            let info: (name: String, icon: NSImage?)
            if let cached = infoCache[group.bundleID] {
                info = cached
            } else {
                info = Self.resolveAppInfo(bundleID: group.bundleID, pid: pidByBundle[group.bundleID])
                infoCache[group.bundleID] = info
            }
            return AudioApp(
                bundleID: group.bundleID,
                name: info.name,
                icon: info.icon,
                processObjectIDs: group.processObjectIDs,
                isPlaying: group.isPlaying
            )
        }

        if apps != newApps {
            apps = newApps
        }

        if isRunning {
            syncProcessListeners(for: snapshots.map(\.objectID))
        }
    }

    // MARK: Listeners

    private func installSystemListener() {
        guard systemListener == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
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
            systemListener = listener
        }
    }

    private func removeSystemListener() {
        guard let listener = systemListener else { return }
        systemListener = nil
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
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

    private func syncProcessListeners(for objectIDs: [AudioObjectID]) {
        let wanted = Set(objectIDs)
        for objectID in Array(processListeners.keys) where !wanted.contains(objectID) {
            removeProcessListener(for: objectID)
        }
        for objectID in wanted where processListeners[objectID] == nil {
            addProcessListener(for: objectID)
        }
    }

    private func addProcessListener(for objectID: AudioObjectID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.refresh()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(objectID, &address, DispatchQueue.main, listener)
        if status == noErr {
            processListeners[objectID] = listener
        }
    }

    private func removeProcessListener(for objectID: AudioObjectID) {
        guard let listener = processListeners.removeValue(forKey: objectID) else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(objectID, &address, DispatchQueue.main, listener)
    }

    private func removeAllProcessListeners() {
        for objectID in Array(processListeners.keys) {
            removeProcessListener(for: objectID)
        }
    }

    // MARK: Timer

    private func startTimer() {
        guard timer == nil else { return }
        let newTimer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.refresh()
            }
        }
        RunLoop.main.add(newTimer, forMode: .common)
        timer = newTimer
    }

    // MARK: App metadata

    private static func resolveAppInfo(bundleID: String, pid: pid_t?) -> (name: String, icon: NSImage?) {
        var runningApp = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        if runningApp == nil, let pid, pid > 0 {
            runningApp = NSRunningApplication(processIdentifier: pid)
        }
        let resolvedName = runningApp?.localizedName
        let name = (resolvedName?.isEmpty == false) ? resolvedName! : bundleID
        return (name, runningApp?.icon)
    }

    // MARK: Core Audio reads

    private static func snapshotProcesses() -> [ProcessSnapshot] {
        var listAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &listAddress,
            0,
            nil,
            &size
        )
        guard sizeStatus == noErr, size >= UInt32(MemoryLayout<AudioObjectID>.size) else { return [] }

        let capacity = Int(size) / MemoryLayout<AudioObjectID>.size
        var objectIDs = [AudioObjectID](repeating: 0, count: capacity)
        var dataSize = size
        let status = objectIDs.withUnsafeMutableBufferPointer { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return kAudio_ParamError }
            return AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &listAddress,
                0,
                nil,
                &dataSize,
                base
            )
        }
        guard status == noErr else { return [] }

        let count = min(capacity, Int(dataSize) / MemoryLayout<AudioObjectID>.size)
        var snapshots: [ProcessSnapshot] = []
        snapshots.reserveCapacity(count)

        for objectID in objectIDs.prefix(count) {
            guard let bundleID = readString(objectID, selector: kAudioProcessPropertyBundleID), !bundleID.isEmpty else {
                continue
            }
            let pid = readPID(objectID) ?? 0
            let isRunningOutput = readUInt32(objectID, selector: kAudioProcessPropertyIsRunningOutput) ?? 0
            snapshots.append(
                ProcessSnapshot(
                    objectID: objectID,
                    pid: pid,
                    bundleID: bundleID,
                    isRunningOutput: isRunningOutput != 0
                )
            )
        }
        return snapshots
    }

    private static func readPID(_ objectID: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func readUInt32(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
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
