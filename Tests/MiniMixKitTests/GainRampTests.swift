import CoreAudio
import Foundation
import Testing
@testable import MiniMixKit

// Pure-logic tests only: no Core Audio objects are created here. The render
// tests below use synthetic, heap-allocated AudioBufferLists and never touch
// the HAL.

private func processOnes(
    _ ramp: inout GainRamp,
    count: Int
) -> [Float] {
    var samples = [Float](repeating: 1, count: count)
    samples.withUnsafeMutableBufferPointer { buffer in
        ramp.process(buffer.baseAddress!, count: buffer.count)
    }
    return samples
}

@Test func initialGainIsClamped() {
    let above = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 2.5)
    #expect(above.current == 1)
    #expect(above.target == 1)

    let below = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: -0.5)
    #expect(below.current == 0)
    #expect(below.target == 0)

    let mid = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 0.4)
    #expect(mid.current == 0.4)
    #expect(mid.target == 0.4)

    let nan = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: .nan)
    #expect(nan.current == 0)
    #expect(nan.target == 0)
}

@Test func targetIsClampedOnSet() {
    var ramp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 0.5)

    ramp.target = 1.5
    #expect(ramp.target == 1)

    ramp.target = -0.25
    #expect(ramp.target == 0)

    ramp.target = .infinity
    #expect(ramp.target == 1)

    ramp.target = -.infinity
    #expect(ramp.target == 0)

    ramp.target = .nan
    #expect(ramp.target == 0)

    ramp.target = 0.6
    #expect(ramp.target == 0.6)
}

@Test func rampApproachesLowerTargetMonotonically() {
    let sampleRate = 48_000.0
    let smoothingTime = 0.03
    var ramp = GainRamp(sampleRate: sampleRate, smoothingTime: smoothingTime, initial: 1)
    ramp.target = 0.25

    let chunk = 64
    // Five time constants: remaining error should be e^-5 (~0.7%) of the step.
    let chunks = Int(sampleRate * smoothingTime * 5) / chunk
    var previous = ramp.current
    var allSamples: [Float] = []
    allSamples.reserveCapacity(chunks * chunk)

    for _ in 0..<chunks {
        let chunkSamples = processOnes(&ramp, count: chunk)
        let now = ramp.current
        #expect(now <= previous, "gain must not increase while approaching a lower target")
        #expect(now >= 0.25, "gain must not undershoot the target")
        previous = now
        allSamples.append(contentsOf: chunkSamples)
    }

    #expect(ramp.current < 1, "ramp should have moved")
    #expect(abs(ramp.current - 0.25) < 0.01, "ramp should be close to target after 5 time constants")
    #expect(ramp.current >= 0.25)

    // Output samples themselves are monotonically non-increasing and stay in
    // [target, initial].
    var last: Float = 1
    for sample in allSamples {
        #expect(sample >= 0.25 && sample <= 1.0)
        #expect(sample <= last)
        last = sample
    }
}

@Test func rampApproachesHigherTargetMonotonically() {
    let sampleRate = 48_000.0
    let smoothingTime = 0.03
    var ramp = GainRamp(sampleRate: sampleRate, smoothingTime: smoothingTime, initial: 0)
    ramp.target = 0.8

    let chunk = 128
    let chunks = Int(sampleRate * smoothingTime * 5) / chunk
    var previous = ramp.current
    var allSamples: [Float] = []
    allSamples.reserveCapacity(chunks * chunk)

    for _ in 0..<chunks {
        let chunkSamples = processOnes(&ramp, count: chunk)
        let now = ramp.current
        #expect(now >= previous, "gain must not decrease while approaching a higher target")
        #expect(now <= 0.8, "gain must not overshoot the target")
        previous = now
        allSamples.append(contentsOf: chunkSamples)
    }

    #expect(ramp.current > 0)
    #expect(abs(ramp.current - 0.8) < 0.01)
    #expect(ramp.current <= 0.8)

    var last: Float = 0
    for sample in allSamples {
        #expect(sample >= 0 && sample <= 0.8)
        #expect(sample >= last)
        last = sample
    }
}

@Test func rampDecaysToZeroMonotonically() {
    let sampleRate = 48_000.0
    let smoothingTime = 0.03
    var ramp = GainRamp(sampleRate: sampleRate, smoothingTime: smoothingTime, initial: 1)
    ramp.target = 0

    let chunk = 256
    // Ten time constants: residual error < 0.0001 of the original step.
    let chunks = Int(sampleRate * smoothingTime * 10) / chunk
    var previous = ramp.current
    var allSamples: [Float] = []
    allSamples.reserveCapacity(chunks * chunk)

    for _ in 0..<chunks {
        let chunkSamples = processOnes(&ramp, count: chunk)
        let now = ramp.current
        #expect(now <= previous)
        #expect(now >= 0)
        previous = now
        allSamples.append(contentsOf: chunkSamples)
    }

    #expect(ramp.current >= 0)
    #expect(ramp.current < 0.001, "gain should be effectively silent after 10 time constants")
    #expect(allSamples.allSatisfy { $0 >= 0 && $0 <= 1 })
}

@Test func gainReachesExactZeroAndSilences() {
    // A long buffer with target 0 must never go negative and must get to
    // exact zero once the smoothing has settled.
    var ramp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 1)
    ramp.target = 0
    let samples = processOnes(&ramp, count: 48_000)
    #expect(ramp.current >= 0)
    #expect(samples.allSatisfy { $0 >= 0 })
    #expect(samples.allSatisfy { $0.isFinite })
    #expect(samples.last! < 0.001)
}

@Test func zeroAndNegativeCountAreNoOps() {
    var ramp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 0.75)
    ramp.target = 0.25
    let before = ramp

    var samples: [Float] = [0.5, -0.5, 1.0]
    let snapshot = samples
    samples.withUnsafeMutableBufferPointer { buffer in
        ramp.process(buffer.baseAddress!, count: 0)
        ramp.process(buffer.baseAddress!, count: -7)
        ramp.process(buffer.baseAddress!, count: 0, stride: 2)
        ramp.process(buffer.baseAddress!, count: -1, stride: 2)
    }

    #expect(samples == snapshot)
    #expect(ramp == before)
}

@Test func zeroOrInvalidSampleRateDoesNotProduceNaN() {
    for rate in [0.0, -48_000.0, .nan, .infinity] {
        var ramp = GainRamp(sampleRate: rate, smoothingTime: 0.03, initial: 0.2)
        ramp.target = 0.8
        let samples = processOnes(&ramp, count: 4)
        #expect(ramp.current == 0.8, "sampleRate \(rate) should fall back to an immediate step")
        #expect(samples.allSatisfy { $0 == 0.8 })
        #expect(!ramp.current.isNaN)
    }
}

@Test func zeroOrInvalidSmoothingTimeDoesNotProduceNaN() {
    for time in [0.0, -0.03, .nan, .infinity] {
        var ramp = GainRamp(sampleRate: 48_000, smoothingTime: time, initial: 1)
        ramp.target = 0.4
        let samples = processOnes(&ramp, count: 2)
        #expect(ramp.current == 0.4)
        #expect(samples.allSatisfy { $0 == 0.4 })
        #expect(!ramp.current.isNaN)
    }
}

@Test func resetJumpsToClampedValueAndStaysThere() {
    var ramp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 1)
    ramp.target = 0
    _ = processOnes(&ramp, count: 500)
    #expect(ramp.current < 1)

    ramp.reset(to: 0.5)
    #expect(ramp.current == 0.5)
    #expect(ramp.target == 0.5)

    let samples = processOnes(&ramp, count: 32)
    #expect(samples.allSatisfy { $0 == 0.5 })
    #expect(ramp.current == 0.5)

    ramp.reset(to: 3.0)
    #expect(ramp.current == 1)
    #expect(ramp.target == 1)

    ramp.reset(to: -3.0)
    #expect(ramp.current == 0)
    #expect(ramp.target == 0)
}

@Test func steadyStateMultipliesByExactlyCurrentGain() {
    var ramp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 0.375)
    var samples: [Float] = [2.0, -1.0, 0.5, 0.0]
    samples.withUnsafeMutableBufferPointer { buffer in
        ramp.process(buffer.baseAddress!, count: buffer.count)
    }
    #expect(samples == [0.75, -0.375, 0.1875, 0.0])
    #expect(ramp.current == 0.375)

    var unity = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 1)
    var untouched: [Float] = [0.1, -0.2, 0.3]
    untouched.withUnsafeMutableBufferPointer { buffer in
        unity.process(buffer.baseAddress!, count: buffer.count)
    }
    #expect(untouched == [0.1, -0.2, 0.3])
    #expect(unity.current == 1)
}

@Test func stridedProcessTouchesOnlySelectedChannel() {
    var ramp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 0.5)
    var interleaved: [Float] = [1.0, 10.0, 2.0, 20.0, 3.0, 30.0]
    interleaved.withUnsafeMutableBufferPointer { buffer in
        // Right channel only (offset 1, stride 2).
        ramp.process(buffer.baseAddress! + 1, count: 3, stride: 2)
    }
    #expect(interleaved == [1.0, 5.0, 2.0, 10.0, 3.0, 15.0])
    #expect(ramp.current == 0.5)
}

@Test func copyProcessWritesGainedOutputWithoutTouchingInput() {
    var ramp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 0.5)
    let input: [Float] = [1.0, -2.0, 4.0]
    var output = [Float](repeating: 0, count: 3)
    input.withUnsafeBufferPointer { inBuffer in
        output.withUnsafeMutableBufferPointer { outBuffer in
            ramp.process(input: inBuffer.baseAddress!, output: outBuffer.baseAddress!, count: 3)
        }
    }
    #expect(output == [0.5, -1.0, 2.0])
    #expect(input == [1.0, -2.0, 4.0])
    #expect(ramp.current == 0.5)
}

@Test func copyProcessHandlesInterleavedStrides() {
    // One interleaved stereo buffer (L,R,L,R): copy the left channel into a
    // mono output and the right channel into another mono output.
    var leftRamp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 0.5)
    var rightRamp = GainRamp(sampleRate: 48_000, smoothingTime: 0.03, initial: 0.25)
    let input: [Float] = [2.0, 8.0, 4.0, 12.0]
    var left = [Float](repeating: 0, count: 2)
    var right = [Float](repeating: 0, count: 2)
    input.withUnsafeBufferPointer { inBuffer in
        left.withUnsafeMutableBufferPointer { outBuffer in
            leftRamp.process(
                input: inBuffer.baseAddress!,
                output: outBuffer.baseAddress!,
                count: 2,
                inputStride: 2,
                outputStride: 1
            )
        }
        right.withUnsafeMutableBufferPointer { outBuffer in
            rightRamp.process(
                input: inBuffer.baseAddress! + 1,
                output: outBuffer.baseAddress!,
                count: 2,
                inputStride: 2,
                outputStride: 1
            )
        }
    }
    #expect(left == [1.0, 2.0])
    #expect(right == [2.0, 3.0])
}

@Test func coefficientMatchesTimeConstant() {
    // After exactly one time constant's worth of samples, the remaining
    // distance to the target should be ~e^-1 of the original step.
    let sampleRate = 48_000.0
    let smoothingTime = 0.03
    let frames = Int(sampleRate * smoothingTime)
    var ramp = GainRamp(sampleRate: sampleRate, smoothingTime: smoothingTime, initial: 1)
    ramp.target = 0
    _ = processOnes(&ramp, count: frames)
    let remaining = Double(ramp.current)
    #expect(remaining > 0.30 && remaining < 0.44, "expected ~e^-1 = 0.368, got \(remaining)")
}

// MARK: - Realtime render path (synthetic buffers only)

/// Description of one synthetic input `AudioBuffer`. `samples` is flattened
/// (interleaved for multi-channel buffers); `nil` produces a NULL `mData`.
private struct InputBufferSpec {
    var channels: Int
    var frames: Int
    var samples: [Float]?
}

private func withRenderContext(
    initial: Float,
    target: Float,
    _ body: (TapRenderContext, UnsafeMutablePointer<Float>) -> Void
) {
    let slot = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    slot.initialize(to: target)
    let context = TapRenderContext(
        sampleRate: 48_000,
        smoothingTime: 0.03,
        initialGain: initial,
        targetSlot: slot
    )
    defer {
        slot.deinitialize(count: 1)
        slot.deallocate()
    }
    body(context, slot)
}

/// Builds synthetic AudioBufferLists, calls `render`, and returns each output
/// buffer's raw samples. `inputs == nil` passes a NULL input list.
private func renderSynthetic(
    context: TapRenderContext,
    inputs: [InputBufferSpec]?,
    outputs: [(channels: Int, frames: Int)],
    outputFill: Float = 9
) -> [[Float]] {
    var inputPtrs: [UnsafeMutablePointer<Float>?] = []
    if let inputs {
        for spec in inputs {
            if let samples = spec.samples {
                let count = spec.channels * spec.frames
                precondition(samples.count == count)
                let ptr = UnsafeMutablePointer<Float>.allocate(capacity: count)
                for i in 0..<count { ptr[i] = samples[i] }
                inputPtrs.append(ptr)
            } else {
                inputPtrs.append(nil)
            }
        }
    }
    defer { for ptr in inputPtrs { ptr?.deallocate() } }

    var outputPtrs: [UnsafeMutablePointer<Float>] = []
    for spec in outputs {
        let count = spec.channels * spec.frames
        let ptr = UnsafeMutablePointer<Float>.allocate(capacity: max(count, 1))
        for i in 0..<count { ptr[i] = outputFill }
        outputPtrs.append(ptr)
    }
    defer { for ptr in outputPtrs { ptr.deallocate() } }

    let inputList: UnsafeMutableAudioBufferListPointer? = inputs == nil
        ? nil
        : AudioBufferList.allocate(maximumBuffers: max(1, inputs!.count))
    let outputList = AudioBufferList.allocate(maximumBuffers: max(1, outputs.count))
    defer {
        if let inputList { free(inputList.unsafeMutablePointer) }
        free(outputList.unsafeMutablePointer)
    }

    if let inputList, let inputs {
        inputList.count = inputs.count
        for i in 0..<inputs.count {
            let byteSize = inputs[i].channels * inputs[i].frames * MemoryLayout<Float>.size
            inputList[i] = AudioBuffer(
                mNumberChannels: UInt32(inputs[i].channels),
                mDataByteSize: UInt32(byteSize),
                mData: inputPtrs[i].map { UnsafeMutableRawPointer($0) }
            )
        }
    }
    outputList.count = outputs.count
    for i in 0..<outputs.count {
        let byteSize = outputs[i].channels * outputs[i].frames * MemoryLayout<Float>.size
        outputList[i] = AudioBuffer(
            mNumberChannels: UInt32(outputs[i].channels),
            mDataByteSize: UInt32(byteSize),
            mData: UnsafeMutableRawPointer(outputPtrs[i])
        )
    }

    context.render(
        inputList: inputList.map { UnsafePointer($0.unsafeMutablePointer) },
        outputList: outputList.unsafeMutablePointer
    )

    return outputPtrs.enumerated().map { index, ptr in
        let count = outputs[index].channels * outputs[index].frames
        return (0..<count).map { ptr[$0] }
    }
}

@Test func renderCopiesStereoNonInterleavedWithConstantGain() {
    withRenderContext(initial: 0.5, target: 0.5) { context, _ in
        let result = renderSynthetic(
            context: context,
            inputs: [
                InputBufferSpec(channels: 1, frames: 4, samples: [1, 2, 3, 4]),
                InputBufferSpec(channels: 1, frames: 4, samples: [-1, -2, -3, -4]),
            ],
            outputs: [(channels: 1, frames: 4), (channels: 1, frames: 4)]
        )
        #expect(result[0] == [0.5, 1, 1.5, 2])
        #expect(result[1] == [-0.5, -1, -1.5, -2])
    }
}

@Test func renderMapsInterleavedStereoInputToMonoOutputs() {
    withRenderContext(initial: 0.5, target: 0.5) { context, _ in
        let result = renderSynthetic(
            context: context,
            inputs: [InputBufferSpec(channels: 2, frames: 2, samples: [1, 10, 2, 20])],
            outputs: [(channels: 1, frames: 2), (channels: 1, frames: 2)]
        )
        #expect(result[0] == [0.5, 1])
        #expect(result[1] == [5, 10])
    }
}

@Test func renderMapsMonoInputsToInterleavedStereoOutput() {
    withRenderContext(initial: 0.5, target: 0.5) { context, _ in
        let result = renderSynthetic(
            context: context,
            inputs: [
                InputBufferSpec(channels: 1, frames: 2, samples: [2, 4]),
                InputBufferSpec(channels: 1, frames: 2, samples: [6, 8]),
            ],
            outputs: [(channels: 2, frames: 2)]
        )
        // Interleaved L,R,L,R.
        #expect(result[0] == [1, 3, 2, 4])
    }
}

@Test func renderWrapsInputChannelsForSurroundOutput() {
    withRenderContext(initial: 1, target: 1) { context, _ in
        let result = renderSynthetic(
            context: context,
            inputs: [
                InputBufferSpec(channels: 1, frames: 2, samples: [1, 2]),
                InputBufferSpec(channels: 1, frames: 2, samples: [3, 4]),
            ],
            outputs: [(channels: 4, frames: 2)]
        )
        // Four interleaved channels per frame: L, R, L, R.
        #expect(result[0] == [1, 3, 1, 3, 2, 4, 2, 4])
    }
}

@Test func renderZeroesOutputsWhenInputIsMissingOrNull() {
    withRenderContext(initial: 1, target: 1) { context, _ in
        // NULL input list.
        var result = renderSynthetic(
            context: context,
            inputs: nil,
            outputs: [(channels: 1, frames: 3), (channels: 1, frames: 3)]
        )
        #expect(result[0] == [0, 0, 0])
        #expect(result[1] == [0, 0, 0])

        // Empty input list (zero buffers).
        result = renderSynthetic(
            context: context,
            inputs: [],
            outputs: [(channels: 1, frames: 3), (channels: 1, frames: 3)]
        )
        #expect(result[0] == [0, 0, 0])
        #expect(result[1] == [0, 0, 0])

        // Left input buffer present but with NULL mData: only that output
        // channel is zeroed; the right channel still maps to its valid input.
        result = renderSynthetic(
            context: context,
            inputs: [
                InputBufferSpec(channels: 1, frames: 2, samples: nil),
                InputBufferSpec(channels: 1, frames: 2, samples: [1, 1]),
            ],
            outputs: [(channels: 1, frames: 3), (channels: 1, frames: 3)]
        )
        #expect(result[0] == [0, 0, 0])
        #expect(result[1] == [1, 1, 0])
    }
}

@Test func renderZeroesTailWhenInputIsShorterThanOutput() {
    withRenderContext(initial: 1, target: 1) { context, _ in
        let result = renderSynthetic(
            context: context,
            inputs: [
                InputBufferSpec(channels: 1, frames: 2, samples: [0.5, 1]),
                InputBufferSpec(channels: 1, frames: 2, samples: [1, 2]),
            ],
            outputs: [(channels: 1, frames: 5), (channels: 1, frames: 5)]
        )
        #expect(result[0] == [0.5, 1, 0, 0, 0])
        #expect(result[1] == [1, 2, 0, 0, 0])
    }
}

@Test func renderHandlesZeroFrameOutputBuffers() {
    withRenderContext(initial: 1, target: 1) { context, _ in
        let result = renderSynthetic(
            context: context,
            inputs: [InputBufferSpec(channels: 1, frames: 2, samples: [1, 2])],
            outputs: [(channels: 1, frames: 0), (channels: 2, frames: 0)]
        )
        #expect(result[0].isEmpty)
        #expect(result[1].isEmpty)
    }
}

@Test func renderRampsTowardTargetAcrossBuffersAndPicksUpNewTargetSlot() {
    withRenderContext(initial: 1, target: 0) { context, slot in
        let inputs = [
            InputBufferSpec(channels: 1, frames: 100, samples: [Float](repeating: 1, count: 100)),
            InputBufferSpec(channels: 1, frames: 100, samples: [Float](repeating: 1, count: 100)),
        ]
        let result = renderSynthetic(
            context: context,
            inputs: inputs,
            outputs: [(channels: 1, frames: 100), (channels: 1, frames: 100)]
        )
        let left = result[0]
        let right = result[1]

        // Left channel decays smoothly from 1 toward 0.
        #expect(left.first! < 1 && left.first! > 0.9)
        for i in 1..<left.count {
            #expect(left[i] <= left[i - 1])
            #expect(left[i] >= 0)
        }
        // Right channel continues the same ramp rather than restarting.
        #expect(right.first! < left.last!)
        for i in 1..<right.count {
            #expect(right[i] <= right[i - 1])
            #expect(right[i] >= 0)
        }
        #expect(context.ramp.current == right.last)

        // Writing a new target into the shared slot is picked up next buffer,
        // still without a jump.
        slot.pointee = 1
        let previousGain = context.ramp.current
        let second = renderSynthetic(
            context: context,
            inputs: [InputBufferSpec(channels: 1, frames: 50, samples: [Float](repeating: 1, count: 50))],
            outputs: [(channels: 1, frames: 50)]
        )[0]
        #expect(second.first! > previousGain, "ramp should start rising toward the new target")
        #expect(
            second.first! < previousGain + (1 - previousGain) * 0.1,
            "ramp should not jump straight to the new target"
        )
        for i in 1..<second.count {
            #expect(second[i] >= second[i - 1])
            #expect(second[i] <= 1)
        }
    }
}
