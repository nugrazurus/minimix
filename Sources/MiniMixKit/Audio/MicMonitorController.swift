@preconcurrency import AVFoundation
import AudioToolbox
import Combine
import CoreAudio
import Foundation
import os

private let micLog = Logger(subsystem: "dev.nugra.minimix", category: "MicMonitor")

// MARK: - Errors

public enum MicMonitorError: Error, LocalizedError, Equatable {
    case permissionDenied
    case inputDeviceUnavailable
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microphone access is not authorized. Allow MiniMix in System Settings > Privacy & Security > Microphone."
        case .inputDeviceUnavailable:
            return "No usable microphone input device is available."
        case .engineStartFailed(let reason):
            return "Could not start microphone monitoring: \(reason)"
        }
    }
}

// MARK: - Pure helper math

/// Pure level/gain math shared by the monitor and its unit tests. It touches no audio
/// hardware, so it is safe to exercise from tests on any machine.
enum MicMonitorMath {
    static let defaultAttack: Float = 0.6
    static let defaultRelease: Float = 0.12
    static let zeroSnapThreshold: Float = 0.0005

    /// Clamps a software or hardware gain to 0...1. NaN maps to 0.
    static func clampGain(_ value: Float) -> Float {
        guard !value.isNaN else { return 0 }
        return min(max(value, 0), 1)
    }

    /// Effective linear gain applied to samples: mute always wins over gain.
    static func effectiveGain(gain: Float, isMuted: Bool) -> Float {
        isMuted ? 0 : clampGain(gain)
    }

    /// Peak absolute sample magnitude of a block, clamped to 0...1. Empty input yields 0.
    static func peakLevel(_ samples: [Float]) -> Float {
        samples.withUnsafeBufferPointer { peakLevel($0) }
    }

    static func peakLevel(_ samples: UnsafeBufferPointer<Float>) -> Float {
        var peak: Float = 0
        for sample in samples {
            let magnitude = abs(sample)
            if magnitude > peak { peak = magnitude }
        }
        return min(peak, 1)
    }

    /// One exponential smoothing step towards `target`. Rising levels use `attack`,
    /// falling levels use `release`. A decaying level snaps to exactly 0 once it drops
    /// below `zeroSnapThreshold`, so an idle meter fully settles.
    static func smoothedLevel(
        current: Float,
        target: Float,
        attack: Float = MicMonitorMath.defaultAttack,
        release: Float = MicMonitorMath.defaultRelease
    ) -> Float {
        let from = clampGain(current)
        let to = clampGain(target)
        let coefficient = to > from ? clampGain(attack) : clampGain(release)
        let next = clampGain(from + (to - from) * coefficient)
        if to == 0, next < zeroSnapThreshold { return 0 }
        return next
    }
}

// MARK: - Real-time shared state

/// State shared between the main actor and the real-time tap callback. Every mutable
/// value the audio thread reads or writes is guarded by a small unfair lock.
private final class MonitorTapState: @unchecked Sendable {
    private let gainLock: OSAllocatedUnfairLock<Float>
    private let peakLock: OSAllocatedUnfairLock<Float>
    private let callbackLock: OSAllocatedUnfairLock<Int>
    let pool: MonitorBufferPool

    /// Increments and returns the tap callback count (diagnostics only).
    func noteCallback() -> Int {
        callbackLock.withLock { count in
            count += 1
            return count
        }
    }

    init(format: AVAudioFormat, poolCapacity: AVAudioFrameCount, bufferCount: Int, initialGain: Float) {
        gainLock = OSAllocatedUnfairLock(initialState: initialGain)
        peakLock = OSAllocatedUnfairLock(initialState: Float(0))
        callbackLock = OSAllocatedUnfairLock(initialState: 0)
        pool = MonitorBufferPool(format: format, capacity: poolCapacity, initialCount: bufferCount)
    }

    func setGain(_ value: Float) {
        gainLock.withLock { $0 = value }
    }

    func currentGain() -> Float {
        gainLock.withLock { $0 }
    }

    /// Keeps the largest peak seen since the last `drainPeak()`.
    func recordPeak(_ value: Float) {
        peakLock.withLock { peak in
            if value > peak { peak = value }
        }
    }

    /// Returns the largest peak seen since the previous call and resets it to 0.
    func drainPeak() -> Float {
        peakLock.withLock { peak in
            let value = peak
            peak = 0
            return value
        }
    }
}

/// Small pool of reusable PCM buffers so the tap callback normally does not allocate.
/// A buffer goes back to the pool once the player finishes it; if the pool is exhausted
/// (or a larger buffer is needed) a fresh buffer is allocated as a fallback.
private final class MonitorBufferPool: @unchecked Sendable {
    private let lock = NSLock()
    private let format: AVAudioFormat
    private let capacity: AVAudioFrameCount
    private let maxCount: Int
    private var available: [AVAudioPCMBuffer]

    init(format: AVAudioFormat, capacity: AVAudioFrameCount, initialCount: Int) {
        self.format = format
        self.capacity = capacity
        self.maxCount = max(initialCount, 1) * 2
        var buffers: [AVAudioPCMBuffer] = []
        buffers.reserveCapacity(max(initialCount, 1))
        for _ in 0..<max(initialCount, 1) {
            if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) {
                buffers.append(buffer)
            }
        }
        self.available = buffers
    }

    /// Returns a buffer able to hold at least `minimumCapacity` frames.
    func acquire(minimumCapacity: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        lock.lock()
        if let index = available.firstIndex(where: { $0.frameCapacity >= minimumCapacity }) {
            let buffer = available.remove(at: index)
            lock.unlock()
            return buffer
        }
        lock.unlock()
        return AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(capacity, minimumCapacity))
    }

    /// Returns a buffer to the pool. Oversized fallback buffers are simply released.
    func release(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameCapacity == capacity else { return }
        lock.lock()
        if available.count < maxCount {
            available.append(buffer)
        }
        lock.unlock()
    }
}

// MARK: - Controller

/// Live microphone monitoring: selected input device -> software gain / mute -> selected
/// output device, built on `AVAudioEngine` (input node tap -> player node -> main mixer ->
/// output node). Published state is main-actor isolated; the tap callback only touches
/// lock-guarded state and never touches published properties.
@MainActor
public final class MicMonitorController: ObservableObject {
    @Published public private(set) var isMonitoring: Bool = false
    /// 0...1, smoothed peak of the post-gain signal.
    @Published public private(set) var inputLevel: Float = 0
    @Published public private(set) var lastError: String? = nil

    /// Software gain 0...1, clamped on write. The audio thread reads the effective value
    /// through a lock, so it is safe to change while monitoring.
    @Published public var gain: Float = 1 {
        didSet {
            let clamped = MicMonitorMath.clampGain(gain)
            if clamped != gain {
                gain = clamped
                return
            }
            publishEffectiveGain()
        }
    }

    /// Mute forces the effective gain to 0 without changing `gain`.
    @Published public var isMuted: Bool = false {
        didSet {
            guard oldValue != isMuted else { return }
            publishEffectiveGain()
        }
    }

    // MARK: Private state

    private struct BufferSizeAdjustment {
        let deviceID: AudioDeviceID
        let previousFrames: UInt32
        let appliedFrames: UInt32
    }

    private static let tapBufferSize: AVAudioFrameCount = 512
    private static let pooledBufferCapacity: AVAudioFrameCount = 1024
    private static let pooledBufferCount = 8
    private static let levelUpdateInterval: DispatchTimeInterval = .milliseconds(50)
    private static let lowLatencyBufferFrames: UInt32 = 256

    /// Capture and playback run in separate `AVAudioEngine` instances because macOS only lets
    /// the first-instantiated I/O node of one engine bind a non-default device: once both
    /// `inputNode` and `outputNode` exist on a single engine, `kAudioOutputUnitProperty_CurrentDevice`
    /// fails with `-10851` (kAudioUnitErr_InvalidPropertyValue). One engine owns the input
    /// device (and its tap), the other owns the output device (and the monitor player).
    private var captureEngine: AVAudioEngine?
    private var playbackEngine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var tapState: MonitorTapState?
    private var hasInstalledTap = false
    private var levelTimer: DispatchSourceTimer?
    private var smoothedLevel: Float = 0
    private var ioBufferDuration: TimeInterval = 0
    private var bufferAdjustment: BufferSizeAdjustment?
    private var configObservers: [NSObjectProtocol] = []

    public init() {}

    deinit {
        levelTimer?.cancel()
        if let captureEngine {
            if hasInstalledTap {
                captureEngine.inputNode.removeTap(onBus: 0)
            }
            captureEngine.stop()
        }
        player?.stop()
        playbackEngine?.stop()
        if let adjustment = bufferAdjustment, adjustment.appliedFrames != adjustment.previousFrames {
            Self.restoreBufferFrameSize(deviceID: adjustment.deviceID, frames: adjustment.previousFrames)
        }
    }

    // MARK: Permission

    /// Current microphone TCC status. Never prompts.
    public static var microphoneAuthorizationStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    /// Requests microphone permission if not determined. Returns true only if authorized.
    public static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: Start / stop

    /// Starts live mic passthrough: input device (UID or nil = system default) -> software
    /// gain -> output device (UID or nil = system default).
    /// Throws `MicMonitorError.permissionDenied` without starting anything when access is
    /// denied/not granted.
    public func start(inputDeviceUID: String?, outputDeviceUID: String?) async throws {
        stop()

        // Ask for permission before touching AVAudioEngine's input node so a denial never
        // prompts late or creates an input IO unit.
        let authorized = await Self.requestMicrophoneAccess()
        guard authorized else {
            let error = MicMonitorError.permissionDenied
            lastError = error.localizedDescription
            isMonitoring = false
            throw error
        }

        // The permission await can suspend; a concurrent start may have completed meanwhile.
        if captureEngine != nil || playbackEngine != nil || isMonitoring {
            stop()
        }

        do {
            try startEngine(inputDeviceUID: inputDeviceUID, outputDeviceUID: outputDeviceUID)
            micLog.info("start succeeded: monitoring=\(self.isMonitoring, privacy: .public) latency=\(self.estimatedLatency ?? -1, privacy: .public)")
        } catch {
            micLog.error("start failed: \(error.localizedDescription, privacy: .public)")
            cleanupAfterFailedStart()
            lastError = error.localizedDescription
            throw error
        }
    }

    /// Stops monitoring and releases the microphone. Idempotent.
    public func stop() {
        levelTimer?.cancel()
        levelTimer = nil
        teardownAudio()
        smoothedLevel = 0
        if inputLevel != 0 { inputLevel = 0 }
        if isMonitoring { isMonitoring = false }
        if lastError != nil { lastError = nil }
    }

    /// Approximate output latency in seconds: the output node's presentation latency
    /// (hardware/driver latency) plus one output IO buffer. It excludes input buffering,
    /// engine graph processing and wireless transport latency, so treat it as a rough
    /// lower bound. Nil when not running.
    public var estimatedLatency: TimeInterval? {
        guard isMonitoring, let playbackEngine else { return nil }
        let presentation = playbackEngine.outputNode.outputPresentationLatency
        return max(0, presentation + ioBufferDuration)
    }

    // MARK: Engine setup

    private func startEngine(inputDeviceUID: String?, outputDeviceUID: String?) throws {
        // Resolve/validate devices before touching AVAudioEngine so missing or unknown
        // hardware fails cleanly and without creating IO nodes.
        var explicitInputDeviceID: AudioDeviceID?
        if let inputDeviceUID, !inputDeviceUID.isEmpty {
            guard let deviceID = MicDeviceMonitor.deviceID(forUID: inputDeviceUID) else {
                throw MicMonitorError.inputDeviceUnavailable
            }
            explicitInputDeviceID = deviceID
        } else {
            guard Self.defaultInputDeviceID() != nil else {
                throw MicMonitorError.inputDeviceUnavailable
            }
        }

        var explicitOutputDeviceID: AudioDeviceID?
        if let outputDeviceUID, !outputDeviceUID.isEmpty {
            guard let deviceID = MicDeviceMonitor.deviceID(forUID: outputDeviceUID) else {
                throw MicMonitorError.engineStartFailed("The selected output device is not available.")
            }
            explicitOutputDeviceID = deviceID
        }

        // IMPORTANT ordering: each engine may bind a non-default device only on the first I/O
        // node that is instantiated. Touching `inputNode` and `outputNode` on the same engine
        // before setting the device makes AudioUnitSetProperty return -10851. So configure the
        // capture engine's input node before anything else, and the playback engine's output
        // node before anything else.
        micLog.info("startEngine inputUID=\(inputDeviceUID ?? "default", privacy: .public) inputID=\(explicitInputDeviceID ?? 0, privacy: .public) outputUID=\(outputDeviceUID ?? "default", privacy: .public) outputID=\(explicitOutputDeviceID ?? 0, privacy: .public)")

        let captureEngine = AVAudioEngine()
        let inputNode = captureEngine.inputNode
        if let explicitInputDeviceID {
            do {
                try Self.selectDevice(explicitInputDeviceID, on: inputNode, failure: .inputDeviceUnavailable)
                micLog.info("capture input device bound")
            } catch {
                micLog.error("capture input device bind failed: \(error.localizedDescription, privacy: .public)")
                throw error
            }
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        micLog.info("input format: \(inputFormat.description, privacy: .public) valid=\(inputFormat.sampleRate > 0 && inputFormat.channelCount > 0, privacy: .public)")
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw MicMonitorError.inputDeviceUnavailable
        }
        guard inputFormat.commonFormat == .pcmFormatFloat32, !inputFormat.isInterleaved else {
            throw MicMonitorError.engineStartFailed("Unsupported microphone sample format.")
        }

        let playbackEngine = AVAudioEngine()
        let outputNode = playbackEngine.outputNode
        if let explicitOutputDeviceID {
            do {
                try Self.selectDevice(
                    explicitOutputDeviceID,
                    on: outputNode,
                    failure: .engineStartFailed("Could not select the chosen output device.")
                )
                micLog.info("playback output device bound")
            } catch {
                micLog.error("playback output device bind failed: \(error.localizedDescription, privacy: .public)")
                throw error
            }
            // Low-latency request, only for an explicitly chosen output device and only
            // when the device accepts and reports back a 256-frame buffer. The previous
            // size is restored in `teardownAudio()`.
            bufferAdjustment = Self.preferLowLatencyBuffer(on: explicitOutputDeviceID)
        }

        let player = AVAudioPlayerNode()
        playbackEngine.attach(player)
        playbackEngine.connect(player, to: playbackEngine.mainMixerNode, format: inputFormat)
        playbackEngine.mainMixerNode.outputVolume = 1

        self.captureEngine = captureEngine
        self.playbackEngine = playbackEngine
        self.player = player

        let tapState = MonitorTapState(
            format: inputFormat,
            poolCapacity: Self.pooledBufferCapacity,
            bufferCount: Self.pooledBufferCount,
            initialGain: MicMonitorMath.effectiveGain(gain: gain, isMuted: isMuted)
        )
        self.tapState = tapState

        // Only lower the output unit's maximum slice when the hardware buffer really is
        // small; a maximum smaller than the hardware buffer would break rendering. The
        // raw AudioUnit call is best-effort and cannot raise an Objective-C exception.
        if let adjustment = bufferAdjustment, let outputUnit = outputNode.audioUnit, adjustment.appliedFrames > 0 {
            var maxFrames = adjustment.appliedFrames
            _ = AudioUnitSetProperty(
                outputUnit,
                kAudioUnitProperty_MaximumFramesPerSlice,
                kAudioUnitScope_Global,
                0,
                &maxFrames,
                UInt32(MemoryLayout<UInt32>.size)
            )
        }

        let tapBlock: AVAudioNodeTapBlock = { [weak self] buffer, _ in
            let sourceFrames = Int(buffer.frameLength)
            guard sourceFrames > 0, let source = buffer.floatChannelData else { return }
            guard let output = tapState.pool.acquire(minimumCapacity: AVAudioFrameCount(sourceFrames)),
                  let destination = output.floatChannelData else {
                return
            }
            let frameCount = min(sourceFrames, Int(output.frameCapacity))
            output.frameLength = AVAudioFrameCount(frameCount)
            let channelCount = min(Int(buffer.format.channelCount), Int(output.format.channelCount))

            let currentGain = tapState.currentGain()
            var peak: Float = 0
            for channel in 0..<channelCount {
                let sourceChannel = source[channel]
                let destinationChannel = destination[channel]
                for frame in 0..<frameCount {
                    let sample = sourceChannel[frame] * currentGain
                    destinationChannel[frame] = sample
                    let magnitude = sample < 0 ? -sample : sample
                    if magnitude > peak { peak = magnitude }
                }
            }
            tapState.recordPeak(min(peak, 1))
            let callbackIndex = tapState.noteCallback()
            if callbackIndex == 1 || callbackIndex % 200 == 0 {
                micLog.info("tap cb=\(callbackIndex, privacy: .public) frames=\(frameCount, privacy: .public) peak=\(peak, privacy: .public) gain=\(currentGain, privacy: .public) playerPlaying=\(player.isPlaying, privacy: .public)")
            }

            if !player.isPlaying {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        self?.resumePlayerIfNeeded()
                    }
                }
            }
            player.scheduleBuffer(
                output,
                at: nil,
                options: [],
                completionCallbackType: .dataPlayedBack
            ) { _ in
                tapState.pool.release(output)
            }
        }

        inputNode.installTap(onBus: 0, bufferSize: Self.tapBufferSize, format: inputFormat, block: tapBlock)
        hasInstalledTap = true

        // Start the output side first so the player is running before the first tap buffer arrives.
        playbackEngine.prepare()
        do {
            try playbackEngine.start()
        } catch {
            micLog.error("playback start failed: \(error.localizedDescription, privacy: .public)")
            throw MicMonitorError.engineStartFailed("Could not start the output device: \(error.localizedDescription)")
        }
        player.play()
        micLog.info("playback started running=\(playbackEngine.isRunning, privacy: .public) playerPlaying=\(player.isPlaying, privacy: .public) outputFormat=\(playbackEngine.outputNode.outputFormat(forBus: 0).description, privacy: .public)")

        captureEngine.prepare()
        do {
            try captureEngine.start()
        } catch {
            micLog.error("capture start failed: \(error.localizedDescription, privacy: .public)")
            throw MicMonitorError.engineStartFailed("Could not start the microphone: \(error.localizedDescription)")
        }
        micLog.info("capture started running=\(captureEngine.isRunning, privacy: .public)")

        let observerCenter = NotificationCenter.default
        configObservers.append(observerCenter.addObserver(forName: .AVAudioEngineConfigurationChange, object: captureEngine, queue: .main) { _ in
            micLog.info("captureEngine configuration change")
        })
        configObservers.append(observerCenter.addObserver(forName: .AVAudioEngineConfigurationChange, object: playbackEngine, queue: .main) { _ in
            micLog.info("playbackEngine configuration change")
        })

        smoothedLevel = 0
        inputLevel = 0
        ioBufferDuration = Self.outputIOBufferDuration(
            engine: playbackEngine,
            outputDeviceID: explicitOutputDeviceID ?? Self.defaultOutputDeviceID()
        )
        isMonitoring = true
        lastError = nil
        startLevelTimer()
    }

    private func teardownAudio() {
        for observer in configObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        configObservers.removeAll()
        if captureEngine != nil || playbackEngine != nil {
            micLog.info("teardownAudio")
        }
        if let captureEngine {
            if hasInstalledTap {
                captureEngine.inputNode.removeTap(onBus: 0)
            }
            captureEngine.stop()
        }
        player?.stop()
        if let playbackEngine {
            playbackEngine.stop()
            if let player {
                playbackEngine.detach(player)
            }
        }
        hasInstalledTap = false
        captureEngine = nil
        playbackEngine = nil
        player = nil
        tapState = nil
        ioBufferDuration = 0
        restoreOutputBufferSize()
    }

    private func cleanupAfterFailedStart() {
        teardownAudio()
        smoothedLevel = 0
        if inputLevel != 0 { inputLevel = 0 }
        isMonitoring = false
    }

    private func resumePlayerIfNeeded() {
        guard isMonitoring, let playbackEngine, playbackEngine.isRunning, let player, !player.isPlaying else { return }
        micLog.info("resumePlayer")
        player.play()
    }

    private func publishEffectiveGain() {
        let effective = MicMonitorMath.effectiveGain(gain: gain, isMuted: isMuted)
        tapState?.setGain(effective)
    }

    // MARK: Level meter

    private func startLevelTimer() {
        levelTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + Self.levelUpdateInterval,
            repeating: Self.levelUpdateInterval,
            leeway: .milliseconds(10)
        )
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.updateLevel()
            }
        }
        timer.resume()
        levelTimer = timer
    }

    private func updateLevel() {
        guard isMonitoring, let tapState else { return }
        let peak = tapState.drainPeak()
        let next = MicMonitorMath.smoothedLevel(current: smoothedLevel, target: peak)
        smoothedLevel = next
        if inputLevel != next {
            inputLevel = next
        }
    }

    // MARK: Core Audio helpers

    private static func selectDevice(
        _ deviceID: AudioDeviceID,
        on node: AVAudioIONode,
        failure: MicMonitorError
    ) throws {
        guard let audioUnit = node.audioUnit else { throw failure }
        var mutableID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else { throw failure }
    }

    private static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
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
        guard status == noErr, deviceID != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return deviceID
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
    }

    private static func defaultOutputDeviceID() -> AudioDeviceID? {
        defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
    }

    private static func bufferFrameSize(for deviceID: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var frames: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &frames) == noErr, frames > 0 else {
            return nil
        }
        return frames
    }

    /// Asks an explicitly chosen output device for a 256-frame IO buffer when the device
    /// allows it. Returns what was actually applied so `stop()` can restore the previous
    /// size. Purely best-effort: any failure leaves the device untouched.
    private static func preferLowLatencyBuffer(on deviceID: AudioDeviceID) -> BufferSizeAdjustment? {
        let target = lowLatencyBufferFrames
        guard let current = bufferFrameSize(for: deviceID), current > target else { return nil }

        var rangeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var range = AudioValueRange(mMinimum: 0, mMaximum: 0)
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        if AudioObjectGetPropertyData(deviceID, &rangeAddress, 0, nil, &rangeSize, &range) == noErr {
            let targetValue = Double(target)
            guard targetValue >= range.mMinimum, targetValue <= range.mMaximum else { return nil }
        }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var requested = target
        guard AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &requested
        ) == noErr else {
            return nil
        }

        guard let applied = bufferFrameSize(for: deviceID) else {
            restoreBufferFrameSize(deviceID: deviceID, frames: current)
            return nil
        }
        return BufferSizeAdjustment(deviceID: deviceID, previousFrames: current, appliedFrames: applied)
    }

    private nonisolated static func restoreBufferFrameSize(deviceID: AudioDeviceID, frames: UInt32) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var previous = frames
        _ = AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            UInt32(MemoryLayout<UInt32>.size),
            &previous
        )
    }

    private func restoreOutputBufferSize() {
        guard let adjustment = bufferAdjustment else { return }
        bufferAdjustment = nil
        guard adjustment.appliedFrames != adjustment.previousFrames else { return }
        Self.restoreBufferFrameSize(deviceID: adjustment.deviceID, frames: adjustment.previousFrames)
    }

    /// One IO buffer period of the output device, used by `estimatedLatency`.
    private static func outputIOBufferDuration(engine: AVAudioEngine, outputDeviceID: AudioDeviceID?) -> TimeInterval {
        let hardwareFormat = engine.outputNode.outputFormat(forBus: 0)
        let sampleRate = hardwareFormat.sampleRate > 0 ? hardwareFormat.sampleRate : 48_000
        if let outputDeviceID, let frames = bufferFrameSize(for: outputDeviceID), frames > 0 {
            return Double(frames) / sampleRate
        }
        return 0
    }
}
