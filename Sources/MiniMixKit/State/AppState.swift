import AppKit
import AVFoundation
import Combine
import CoreAudio
import Foundation

/// Wires the audio monitors/controllers to the SwiftUI views.
@MainActor
public final class AppState: ObservableObject {
    private let processMonitor = AudioProcessMonitor()
    private let deviceMonitor = AudioDeviceMonitor()
    private let micDeviceMonitor = MicDeviceMonitor()
    public let micMonitor = MicMonitorController()
    private let store: VolumeStore

    private var controllers: [String: PerAppAudioController] = [:]
    private var controllerProcessIDs: [String: [AudioObjectID]] = [:]
    private var controllerOutputUIDs: [String: String] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var started = false
    private var displayRefreshTimer: Timer?
    private var isRequestingAudioAccess = false
    /// Settings before the first change made while audio-capture permission is still unknown.
    private var pendingSettingsSnapshot: [String: AppVolumeSetting]?

    // MARK: Published state

    @Published public private(set) var apps: [AudioApp] = []
    /// User-facing rows: only apps currently outputting sound and resolved to a regular app
    /// (helpers merged under their parent; daemons and accessory agents filtered out).
    @Published public private(set) var displayApps: [AudioApp] = []
    @Published public private(set) var settings: [String: AppVolumeSetting] = [:]
    @Published public private(set) var audioCapturePermission: AudioCapturePermissionState = .notRequested
    @Published public private(set) var audioErrorMessage: String?

    @Published public private(set) var outputDevices: [AudioOutputDevice] = []
    @Published public private(set) var defaultOutputUID: String?

    @Published public private(set) var inputDevices: [MicInputDevice] = []
    @Published public private(set) var defaultInputUID: String?
    @Published public var selectedInputUID: String?
    @Published public var selectedMonitorOutputUID: String?
    @Published public private(set) var hardwareVolume: Float?
    @Published public private(set) var softwareGain: Double = 1.0
    @Published public private(set) var isMicMuted: Bool = false
    @Published public private(set) var micLevel: Float = 0
    @Published public private(set) var isMonitoring: Bool = false
    @Published public private(set) var micErrorMessage: String?
    @Published public private(set) var microphoneAuthorization: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .audio)

    // MARK: Init

    public init(store: VolumeStore = VolumeStore()) {
        self.store = store
        var loaded: [String: AppVolumeSetting] = [:]
        for bundleID in store.managedBundleIDs {
            let setting = store.setting(for: bundleID)
            if !setting.isDefault { loaded[bundleID] = setting }
        }
        self.settings = loaded
        bindMonitors()
    }

    private func bindMonitors() {
        processMonitor.$apps
            .receive(on: RunLoop.main)
            .sink { [weak self] apps in
                Task { @MainActor [weak self] in self?.handleApps(apps) }
            }
            .store(in: &cancellables)

        deviceMonitor.$outputDevices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                Task { @MainActor [weak self] in self?.handleOutputDevices(devices) }
            }
            .store(in: &cancellables)

        deviceMonitor.$defaultOutputUID
            .receive(on: RunLoop.main)
            .sink { [weak self] uid in
                Task { @MainActor [weak self] in self?.handleDefaultOutputChange(uid) }
            }
            .store(in: &cancellables)

        micDeviceMonitor.$inputDevices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                Task { @MainActor [weak self] in self?.handleInputDevices(devices) }
            }
            .store(in: &cancellables)

        micDeviceMonitor.$defaultInputUID
            .receive(on: RunLoop.main)
            .sink { [weak self] uid in
                Task { @MainActor [weak self] in
                    self?.defaultInputUID = uid
                    self?.refreshHardwareVolume()
                }
            }
            .store(in: &cancellables)

        micMonitor.$inputLevel
            .receive(on: RunLoop.main)
            .sink { [weak self] level in
                Task { @MainActor [weak self] in self?.micLevel = level }
            }
            .store(in: &cancellables)

        micMonitor.$isMonitoring
            .receive(on: RunLoop.main)
            .sink { [weak self] monitoring in
                Task { @MainActor [weak self] in self?.isMonitoring = monitoring }
            }
            .store(in: &cancellables)

        micMonitor.$lastError
            .receive(on: RunLoop.main)
            .sink { [weak self] message in
                Task { @MainActor [weak self] in
                    if let message, !message.isEmpty { self?.micErrorMessage = message }
                }
            }
            .store(in: &cancellables)
    }

    // MARK: Lifecycle

    public func start() {
        guard !started else { return }
        let preflight = AudioCapturePermission.preflight()
        audioCapturePermission = preflight == .granted ? .granted : .notRequested
        microphoneAuthorization = MicMonitorController.microphoneAuthorizationStatus
        // Remove aggregates left behind by a previous crash / kill -9 before creating ours.
        OrphanCleanup.cleanupOrphanedDevices()
        started = true
        processMonitor.start()
        deviceMonitor.start()
        micDeviceMonitor.start()
        refreshDisplayApps()

        // Process metadata (which bundle IDs belong to Dock-visible apps) can become available
        // after the audio process list settles; recompute rows periodically so a helper never
        // stays hidden just because NSRunningApplication registered a moment late.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshDisplayApps() }
        }
        RunLoop.main.add(timer, forMode: .common)
        displayRefreshTimer = timer

        reconcileControllers()
    }

    public func shutdown() {
        guard started else { return }
        started = false
        displayRefreshTimer?.invalidate()
        displayRefreshTimer = nil
        micMonitor.stop()
        teardownAllControllers()
        processMonitor.stop()
        deviceMonitor.stop()
        micDeviceMonitor.stop()
    }

    // MARK: App list

    private func handleApps(_ newApps: [AudioApp]) {
        apps = newApps
        refreshDisplayApps()
    }

    private func refreshDisplayApps() {
        let visible = AppVisibility.visibleApps(from: apps, regularApps: AppVisibility.runningRegularApps())
        guard visible != displayApps else { return }
        displayApps = visible
        reconcileControllers()
    }

    // MARK: Per-app volume control

    public func setVolume(_ volume: Double, for bundleID: String) {
        let clamped = min(max(volume, 0), 1)
        snapshotSettingsIfNeeded()
        var setting = store.setting(for: bundleID)
        setting.volume = clamped
        store.set(setting, for: bundleID)
        publishSettings()
        applyAfterSettingChange()
    }

    public func toggleMute(for bundleID: String) {
        snapshotSettingsIfNeeded()
        var setting = store.setting(for: bundleID)
        setting.muted.toggle()
        store.set(setting, for: bundleID)
        publishSettings()
        applyAfterSettingChange()
    }

    public func resetAll() {
        store.resetAll()
        publishSettings()
        pendingSettingsSnapshot = nil
        teardownAllControllers()
    }

    private func snapshotSettingsIfNeeded() {
        guard audioCapturePermission != .granted, pendingSettingsSnapshot == nil else { return }
        pendingSettingsSnapshot = settings
    }

    private func publishSettings() {
        var next: [String: AppVolumeSetting] = [:]
        for bundleID in store.managedBundleIDs {
            let setting = store.setting(for: bundleID)
            if !setting.isDefault { next[bundleID] = setting }
        }
        settings = next
    }

    private func applyAfterSettingChange() {
        if settings.isEmpty {
            // Everything is back to default: nothing needs a tap or the permission prompt.
            pendingSettingsSnapshot = nil
            reconcileControllers()
            return
        }
        switch audioCapturePermission {
        case .granted:
            reconcileControllers()
        case .notRequested:
            requestAudioCaptureAccess()
        case .denied:
            break
        }
    }

    /// Asks TCC for system-audio access (shows the prompt only when it was not yet determined)
    /// and applies any settings the user changed before the prompt.
    public func requestAudioCaptureAccess() {
        guard audioCapturePermission != .granted, !isRequestingAudioAccess else {
            reconcileControllers()
            return
        }
        isRequestingAudioAccess = true
        Task { @MainActor in
            let result = await AudioCapturePermission.request()
            isRequestingAudioAccess = false
            switch result {
            case .granted:
                audioCapturePermission = .granted
                audioErrorMessage = nil
                pendingSettingsSnapshot = nil
                reconcileControllers()
            case .denied:
                audioCapturePermission = .denied
                audioErrorMessage = "Audio access was denied. Enable Screen & System Audio Recording for MiniMix in System Settings."
                revertPendingSettings()
            case .notRequested:
                // TCC helpers unavailable: proceed and let the first tap trigger the system prompt.
                audioCapturePermission = .granted
                audioErrorMessage = nil
                pendingSettingsSnapshot = nil
                reconcileControllers()
            }
        }
    }

    private func revertPendingSettings() {
        guard let snapshot = pendingSettingsSnapshot else {
            teardownAllControllers()
            return
        }
        store.resetAll()
        for (bundleID, setting) in snapshot {
            store.set(setting, for: bundleID)
        }
        settings = snapshot
        pendingSettingsSnapshot = nil
        teardownAllControllers()
    }

    private func isManaged(_ bundleID: String) -> Bool {
        guard let setting = settings[bundleID] else { return false }
        return !setting.isDefault
    }

    /// Brings the set of active taps in line with the playing, managed apps and current output.
    private func reconcileControllers() {
        guard started else { return }
        let activeApps = displayApps.filter { $0.isPlaying && isManaged($0.bundleID) }
        let activeBundleIDs = Set(activeApps.map(\.bundleID))

        for bundleID in Array(controllers.keys) where !activeBundleIDs.contains(bundleID) {
            teardownController(for: bundleID)
        }

        guard audioCapturePermission == .granted, let outputUID = defaultOutputUID else { return }

        for app in activeApps {
            let setting = store.setting(for: app.bundleID)
            let gain = setting.effectiveGain
            if let controller = controllers[app.bundleID],
               controller.isActive,
               controllerOutputUIDs[app.bundleID] == outputUID,
               controllerProcessIDs[app.bundleID] == app.processObjectIDs {
                controller.setGain(gain)
                continue
            }
            if controllers[app.bundleID] != nil {
                teardownController(for: app.bundleID)
            }
            let controller = PerAppAudioController(outputDeviceUID: outputUID)
            do {
                try controller.activate(processObjectIDs: app.processObjectIDs, initialGain: gain)
                controllers[app.bundleID] = controller
                controllerProcessIDs[app.bundleID] = app.processObjectIDs
                controllerOutputUIDs[app.bundleID] = outputUID
                audioErrorMessage = nil
            } catch {
                audioErrorMessage = "Couldn't control \(app.name): \(error.localizedDescription)"
            }
        }
    }

    private func teardownController(for bundleID: String) {
        controllers[bundleID]?.deactivate()
        controllers.removeValue(forKey: bundleID)
        controllerProcessIDs.removeValue(forKey: bundleID)
        controllerOutputUIDs.removeValue(forKey: bundleID)
    }

    private func teardownAllControllers() {
        for bundleID in Array(controllers.keys) {
            teardownController(for: bundleID)
        }
    }

    // MARK: Output device changes

    private func handleOutputDevices(_ devices: [AudioOutputDevice]) {
        outputDevices = devices
        if let selected = selectedMonitorOutputUID, !devices.contains(where: { $0.uid == selected }) {
            selectedMonitorOutputUID = nil
            if isMonitoring {
                micMonitor.stop()
                isMonitoring = false
                micErrorMessage = "Monitoring stopped because the selected output device was disconnected."
            }
        }
    }

    private func handleDefaultOutputChange(_ newUID: String?) {
        let previous = defaultOutputUID
        defaultOutputUID = newUID
        if let previous, previous != newUID {
            handleDefaultOutputRouteChange(previousUID: previous)
        }
        reconcileControllers()
    }

    private func handleDefaultOutputRouteChange(previousUID: String) {
        guard isMonitoring else { return }
        if selectedMonitorOutputUID == nil || selectedMonitorOutputUID == previousUID {
            micMonitor.stop()
            isMonitoring = false
            micErrorMessage = "Monitoring stopped because the output device changed. Turn monitoring back on when you're ready."
        }
    }

    // MARK: Microphone / karaoke

    public var effectiveInputUID: String? {
        selectedInputUID ?? defaultInputUID
    }

    public var effectiveMonitorOutputUID: String? {
        selectedMonitorOutputUID ?? defaultOutputUID
    }

    public var monitorOutputIsBluetooth: Bool {
        Self.isHighLatencyOutput(uid: effectiveMonitorOutputUID)
    }

    public var isMicrophoneDenied: Bool {
        microphoneAuthorization == .denied || microphoneAuthorization == .restricted
    }

    private func handleInputDevices(_ devices: [MicInputDevice]) {
        inputDevices = devices
        if let selected = selectedInputUID, !devices.contains(where: { $0.uid == selected }) {
            selectedInputUID = nil
            if isMonitoring {
                Task { @MainActor in
                    micMonitor.stop()
                    await startMonitoring()
                }
            }
        }
        refreshHardwareVolume()
    }

    private func refreshHardwareVolume() {
        guard let uid = effectiveInputUID else {
            hardwareVolume = nil
            return
        }
        hardwareVolume = micDeviceMonitor.hardwareVolume(for: uid)
    }

    public func selectInput(_ uid: String) {
        guard selectedInputUID != uid else { return }
        selectedInputUID = uid
        refreshHardwareVolume()
        if isMonitoring {
            Task { @MainActor in
                micMonitor.stop()
                await startMonitoring()
            }
        }
    }

    public func setHardwareVolume(_ volume: Double) {
        guard let uid = effectiveInputUID else { return }
        let value = Float(min(max(volume, 0), 1))
        if micDeviceMonitor.setHardwareVolume(value, for: uid) {
            hardwareVolume = value
        } else {
            refreshHardwareVolume()
        }
    }

    public func setSoftwareGain(_ gain: Double) {
        let clamped = Double(min(max(gain, 0), 1))
        softwareGain = clamped
        micMonitor.gain = Float(clamped)
    }

    public func toggleMicMute() {
        isMicMuted.toggle()
        micMonitor.isMuted = isMicMuted
    }

    public func selectMonitorOutput(_ uid: String) {
        guard effectiveMonitorOutputUID != uid else { return }
        let wasMonitoring = isMonitoring
        if wasMonitoring {
            micMonitor.stop()
            isMonitoring = false
        }
        selectedMonitorOutputUID = uid
        if wasMonitoring {
            micErrorMessage = nil
            Task { @MainActor in await startMonitoring() }
        }
    }

    public func toggleMonitor() {
        if isMonitoring {
            micMonitor.stop()
            isMonitoring = false
            return
        }
        Task { @MainActor in await startMonitoring() }
    }

    private func startMonitoring() async {
        micErrorMessage = nil
        microphoneAuthorization = MicMonitorController.microphoneAuthorizationStatus
        let authorized = await MicMonitorController.requestMicrophoneAccess()
        microphoneAuthorization = MicMonitorController.microphoneAuthorizationStatus
        guard authorized else {
            micErrorMessage = "Microphone access is off. Enable MiniMix in System Settings → Privacy & Security → Microphone."
            return
        }
        micMonitor.gain = Float(softwareGain)
        micMonitor.isMuted = isMicMuted
        do {
            try await micMonitor.start(inputDeviceUID: effectiveInputUID, outputDeviceUID: effectiveMonitorOutputUID)
            isMonitoring = micMonitor.isMonitoring
        } catch {
            isMonitoring = false
            micErrorMessage = error.localizedDescription
        }
    }

    // MARK: Settings deep links

    public func openAudioCaptureSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Helpers

    private static func isHighLatencyOutput(uid: String?) -> Bool {
        guard let uid, let deviceID = AudioDeviceMonitor.deviceID(forUID: uid) else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport)
        guard status == noErr else { return false }
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
            || transport == kAudioDeviceTransportTypeAirPlay
    }
}
