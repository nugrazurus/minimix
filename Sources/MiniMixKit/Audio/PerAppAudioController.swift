import CoreAudio
import Foundation

/// Errors thrown while building the tap → aggregate → IOProc pipeline.
public enum PerAppAudioError: Error, LocalizedError, Equatable {
    /// The configured output device UID could not be resolved, or the device
    /// has no output streams.
    case missingOutputDevice
    /// `AudioHardwareCreateProcessTap` failed.
    case tapCreationFailed(OSStatus)
    /// `AudioHardwareCreateAggregateDevice` failed.
    case aggregateCreationFailed(OSStatus)
    /// `AudioDeviceCreateIOProcIDWithBlock` failed.
    case ioProcCreationFailed(OSStatus)
    /// `AudioDeviceStart` failed.
    case deviceStartFailed(OSStatus)
    /// Reserved for callers that guard against double activation. The
    /// controller itself deactivates and reactivates instead of throwing this.
    case alreadyActive

    public var errorDescription: String? {
        switch self {
        case .missingOutputDevice:
            return "The selected output device is not available or has no output streams."
        case .tapCreationFailed(let status):
            return "Could not create the audio tap (OSStatus \(status)\(Self.codeSuffix(status))). "
                + "Screen & System Audio Recording permission may be denied."
        case .aggregateCreationFailed(let status):
            return "Could not create the private MiniMix audio device (OSStatus \(status)\(Self.codeSuffix(status)))."
        case .ioProcCreationFailed(let status):
            return "Could not attach the audio render callback (OSStatus \(status)\(Self.codeSuffix(status)))."
        case .deviceStartFailed(let status):
            return "Could not start audio playback for the MiniMix audio device "
                + "(OSStatus \(status)\(Self.codeSuffix(status)))."
        case .alreadyActive:
            return "The MiniMix audio pipeline is already active."
        }
    }

    /// Formats an OSStatus as its four-character code when printable, e.g.
    /// `'nope'`, to make the message easier to look up.
    private static func codeSuffix(_ status: OSStatus) -> String {
        let value = UInt32(bitPattern: status)
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return "" }
        return ", '\(String(decoding: bytes, as: UTF8.self))'"
    }
}

/// Owns the real-time render state shared with the IO block.
///
/// Everything the callback touches lives here as plain properties and raw
/// pointers; the callback never allocates, locks, or touches Swift runtime
/// collections.
final class TapRenderContext: @unchecked Sendable {
    /// Target gain slot, owned by `PerAppAudioController` for its entire
    /// lifetime (so writing it from `setGain` can never race with teardown of
    /// this context). Written on any thread, read once per IO cycle by the
    /// callback. A plain aligned `Float` load/store is used on purpose (single
    /// word, no tearing on arm64; MVP trade-off documented in the design notes).
    let targetSlot: UnsafeMutablePointer<Float>

    var ramp: GainRamp

    let sampleRate: Double

    init(sampleRate: Double, smoothingTime: Double, initialGain: Float, targetSlot: UnsafeMutablePointer<Float>) {
        let clamped = GainRamp.clampedGain(initialGain)
        self.sampleRate = sampleRate
        self.targetSlot = targetSlot
        self.ramp = GainRamp(sampleRate: sampleRate, smoothingTime: smoothingTime, initial: clamped)
    }

    /// Called after the IOProc has been destroyed. Makes the render state inert
    /// so nothing can render with stale gain even if the context is held longer
    /// than expected.
    func invalidate() {
        ramp.reset(to: 0)
    }

    // MARK: - Real-time render

    /// Copies the tapped input into the output buffers while applying the
    /// ramped gain.
    ///
    /// Buffer layout handling:
    /// - Each `AudioBuffer` is treated as Float32. Frames in a buffer are
    ///   `mDataByteSize / (4 * max(1, mNumberChannels))`, which covers both
    ///   non-interleaved layouts (several buffers with `mNumberChannels == 1`,
    ///   the common stereo tap/output case) and interleaved layouts (one buffer
    ///   with `mNumberChannels == 2` or more).
    /// - Output channels are matched to input channels by global channel index,
    ///   wrapping around the input channel count (`channel % inputChannels`).
    ///   With 2 mono inputs and 2 mono outputs this is the identity mapping.
    /// - Missing input, short input, or null buffers produce zeros rather than
    ///   stale or garbage output. Output frames beyond the input length are
    ///   zeroed.
    /// - The ramp advances per sample written to an output channel (so a stereo
    ///   frame advances it twice regardless of interleaving).
    func render(
        inputList: UnsafePointer<AudioBufferList>?,
        outputList: UnsafeMutablePointer<AudioBufferList>?
    ) {
        guard let outputList else { return }
        let outputs = UnsafeMutableAudioBufferListPointer(outputList)
        let outputCount = outputs.count
        guard outputCount > 0 else { return }

        // Pick up the latest requested gain once per IO cycle.
        ramp.target = targetSlot.pointee

        guard let inputList else {
            zeroAll(outputs)
            return
        }
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputList))
        let inputCount = inputs.count
        guard inputCount > 0 else {
            zeroAll(outputs)
            return
        }

        var inputTotalChannels = 0
        var index = 0
        while index < inputCount {
            inputTotalChannels += Int(max(1, inputs[index].mNumberChannels))
            index += 1
        }
        guard inputTotalChannels > 0 else {
            zeroAll(outputs)
            return
        }

        let floatSize = MemoryLayout<Float>.size
        var outputChannelBase = 0

        var oi = 0
        while oi < outputCount {
            let outBuffer = outputs[oi]
            let outChannels = Int(max(1, outBuffer.mNumberChannels))
            let outFrames = Int(outBuffer.mDataByteSize) / (floatSize * outChannels)

            guard let outRaw = outBuffer.mData, outFrames > 0 else {
                outputChannelBase += outChannels
                oi += 1
                continue
            }
            let outBase = outRaw.assumingMemoryBound(to: Float.self)

            var oc = 0
            while oc < outChannels {
                let globalChannel = outputChannelBase + oc
                let wantedInputChannel = globalChannel % inputTotalChannels

                // Locate the input buffer and in-buffer channel index that
                // holds `wantedInputChannel`. Channel counts are tiny (1-8), so
                // a linear scan is cheaper than any lookup structure.
                var found = false
                var inData: UnsafeMutableRawPointer?
                var inChannels = 1
                var inChannelOffset = 0
                var inFrames = 0
                var channelCursor = 0
                var ii = 0
                while ii < inputCount {
                    let candidate = inputs[ii]
                    let candidateChannels = Int(max(1, candidate.mNumberChannels))
                    if wantedInputChannel < channelCursor + candidateChannels {
                        inData = candidate.mData
                        inChannels = candidateChannels
                        inChannelOffset = wantedInputChannel - channelCursor
                        inFrames = Int(candidate.mDataByteSize) / (floatSize * candidateChannels)
                        found = true
                        break
                    }
                    channelCursor += candidateChannels
                    ii += 1
                }

                let outChannel = outBase + oc
                if found, let inRaw = inData, inFrames > 0 {
                    let inChannel = inRaw.assumingMemoryBound(to: Float.self) + inChannelOffset
                    let common = min(inFrames, outFrames)
                    ramp.process(
                        input: inChannel,
                        output: outChannel,
                        count: common,
                        inputStride: inChannels,
                        outputStride: outChannels
                    )
                    if common < outFrames {
                        zero(output: outChannel, from: common, to: outFrames, stride: outChannels)
                    }
                } else {
                    zero(output: outChannel, from: 0, to: outFrames, stride: outChannels)
                }
                oc += 1
            }

            outputChannelBase += outChannels
            oi += 1
        }
    }

    @inline(__always)
    private func zeroAll(_ outputs: UnsafeMutableAudioBufferListPointer) {
        var i = 0
        while i < outputs.count {
            let buffer = outputs[i]
            if let raw = buffer.mData, buffer.mDataByteSize > 0 {
                memset(raw, 0, Int(buffer.mDataByteSize))
            }
            i += 1
        }
    }

    @inline(__always)
    private func zero(
        output: UnsafeMutablePointer<Float>,
        from start: Int,
        to end: Int,
        stride: Int
    ) {
        var i = start
        while i < end {
            output[i * stride] = 0
            i += 1
        }
    }
}

/// Builds and owns one app's audio path:
/// process tap → private aggregate device (tap input + output sub-device) →
/// IOProc that re-renders the tap through a smoothed gain into the output
/// device.
///
/// Not actor-isolated: `deinit` must be able to stop and destroy the Core
/// Audio objects synchronously, and `setGain` is intentionally a lock-free
/// write so it can be called from any thread.
public final class PerAppAudioController {
    public private(set) var outputDeviceUID: String

    public private(set) var isActive: Bool = false

    /// Last requested gain, clamped to `0...1`. Before the first `activate` it
    /// is `1`. Kept in sync with the render context's target slot.
    public private(set) var gain: Float = 1

    private let smoothingTime: Double

    /// Preallocated single-Float slot holding the target gain the audio
    /// callback should ramp toward. Owned by the controller for its whole
    /// lifetime so `setGain` is a plain store from any thread and never has to
    /// touch a context that teardown may be releasing.
    private let targetSlot: UnsafeMutablePointer<Float>

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var renderContext: TapRenderContext?

    /// - Parameters:
    ///   - outputDeviceUID: UID of the hardware output device the tapped audio
    ///     should be re-rendered to. Resolved at `activate` time.
    ///   - smoothingTime: Gain ramp time constant in seconds.
    public init(outputDeviceUID: String, smoothingTime: Double = 0.03) {
        self.outputDeviceUID = outputDeviceUID
        self.smoothingTime = smoothingTime
        let slot = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        slot.initialize(to: 1)
        self.targetSlot = slot
    }

    deinit {
        // Synchronous teardown: stop IO, destroy IOProc/aggregate/tap, then
        // release the render state and the target slot.
        deactivate()
        targetSlot.deinitialize(count: 1)
        targetSlot.deallocate()
    }

    /// Builds and starts the pipeline for the given process objects.
    ///
    /// If a pipeline is already running it is torn down first; `.alreadyActive`
    /// is never thrown. On any failure everything created so far is destroyed
    /// in reverse order before the error is thrown, leaving the controller
    /// inactive and the app's original audio untouched.
    ///
    /// - Parameters:
    ///   - processObjectIDs: Core Audio process objects to mix down to stereo.
    ///   - initialGain: Starting gain in `0...1` (clamped). The ramp starts here
    ///     with no glide.
    public func activate(processObjectIDs: [AudioObjectID], initialGain: Float) throws {
        deactivate()

        let clampedInitial = GainRamp.clampedGain(initialGain)

        // 1. Resolve the output device and make sure it can play audio.
        guard let outputDeviceID = TapSupport.deviceID(forUID: outputDeviceUID),
              TapSupport.hasStreams(deviceID: outputDeviceID, scope: kAudioObjectPropertyScopeOutput) else {
            throw PerAppAudioError.missingOutputDevice
        }

        // 2. Process tap: private stereo mixdown, muted-when-tapped.
        let tapUUID = UUID()
        let tapDescription = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        tapDescription.uuid = tapUUID
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .mutedWhenTapped
        tapDescription.name = "MiniMix-\(tapUUID.uuidString)"

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &newTapID)
        guard tapStatus == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            throw PerAppAudioError.tapCreationFailed(tapStatus == noErr ? kAudioHardwareUnspecifiedError : tapStatus)
        }

        // 3. Private aggregate device: output device as main sub-device, tap in
        //    the tap list. The name must keep the "MiniMix-" prefix so orphan
        //    cleanup can recognize it.
        let aggregateUID = UUID().uuidString
        let shortID = String(tapUUID.uuidString.prefix(8))
        let subDevice: [String: Any] = [kAudioSubDeviceUIDKey: outputDeviceUID]
        let subTap: [String: Any] = [
            kAudioSubTapDriftCompensationKey: NSNumber(value: true),
            kAudioSubTapUIDKey: tapUUID.uuidString,
        ]
        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MiniMix-\(shortID)",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: NSNumber(value: true),
            kAudioAggregateDeviceIsStackedKey: NSNumber(value: false),
            kAudioAggregateDeviceTapAutoStartKey: NSNumber(value: true),
            kAudioAggregateDeviceSubDeviceListKey: [subDevice],
            kAudioAggregateDeviceTapListKey: [subTap],
        ]

        var newAggregateID = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(
            aggregateDescription as CFDictionary,
            &newAggregateID
        )
        guard aggregateStatus == noErr, newAggregateID != AudioObjectID(kAudioObjectUnknown) else {
            AudioHardwareDestroyProcessTap(newTapID)
            throw PerAppAudioError.aggregateCreationFailed(
                aggregateStatus == noErr ? kAudioHardwareUnspecifiedError : aggregateStatus
            )
        }

        // 4. Render context + IO block.
        let sampleRate = TapSupport.inputSampleRate(deviceID: newAggregateID) ?? TapSupport.fallbackSampleRate
        let context = TapRenderContext(
            sampleRate: sampleRate,
            smoothingTime: smoothingTime,
            initialGain: clampedInitial,
            targetSlot: targetSlot
        )
        targetSlot.pointee = clampedInitial

        var newIOProcID: AudioDeviceIOProcID?
        let ioStatus = AudioDeviceCreateIOProcIDWithBlock(&newIOProcID, newAggregateID, nil) { _, inInputData, _, outOutputData, _ in
            context.render(inputList: inInputData, outputList: outOutputData)
        }
        guard ioStatus == noErr, let ioProc = newIOProcID else {
            context.invalidate()
            targetSlot.pointee = 0
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            throw PerAppAudioError.ioProcCreationFailed(ioStatus == noErr ? kAudioHardwareUnspecifiedError : ioStatus)
        }

        // 5. Start IO.
        let startStatus = AudioDeviceStart(newAggregateID, ioProc)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(newAggregateID, ioProc)
            context.invalidate()
            targetSlot.pointee = 0
            AudioHardwareDestroyAggregateDevice(newAggregateID)
            AudioHardwareDestroyProcessTap(newTapID)
            throw PerAppAudioError.deviceStartFailed(startStatus)
        }

        // Commit state only once everything succeeded.
        tapID = newTapID
        aggregateID = newAggregateID
        ioProcID = ioProc
        renderContext = context
        gain = clampedInitial
        isActive = true
    }

    /// Requests a new target gain, clamped to `0...1`. Safe to call from any
    /// thread; the audio callback smooths toward the new value over the
    /// configured ramp time. Works whether or not the pipeline is active (the
    /// value is remembered for `gain`).
    public func setGain(_ gain: Float) {
        let clamped = GainRamp.clampedGain(gain)
        self.gain = clamped
        targetSlot.pointee = clamped
    }

    /// Stops IO and destroys the pipeline in reverse order: IOProc → aggregate
    /// device → process tap. Idempotent; safe to call from `deinit`.
    ///
    /// The aggregate device is destroyed before the tap (an aggregate retains
    /// its taps), and only after IO has stopped so the render callback cannot
    /// touch freed device state.
    public func deactivate() {
        if let ioProc = ioProcID {
            if aggregateID != AudioObjectID(kAudioObjectUnknown) {
                AudioDeviceStop(aggregateID, ioProc)
                AudioDeviceDestroyIOProcID(aggregateID, ioProc)
            }
            ioProcID = nil
        }
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        if let context = renderContext {
            // The IOProc has been destroyed, so the callback can no longer run.
            context.invalidate()
            renderContext = nil
        }
        // Zero the shared target slot so a stale gain is never picked up.
        targetSlot.pointee = 0
        isActive = false
    }
}
