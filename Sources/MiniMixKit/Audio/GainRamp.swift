import Foundation

/// A value-type, real-time-safe gain smoother.
///
/// The gain moves toward `target` with one-pole exponential smoothing:
/// `gain += (target - gain) * coefficient` per processed sample, where
/// `coefficient = 1 - exp(-1 / (sampleRate * smoothingTime))`. This makes the
/// gain cover ~63% of the remaining distance in `smoothingTime` seconds and
/// settle (to well under -60 dB of error) in roughly five times that.
///
/// The type has only value-type stored properties and never allocates, locks
/// or formats strings, so it is safe to hold and mutate inside a Core Audio
/// IO block. Gains are always clamped to `0...1`: MiniMix attenuates, it never
/// boosts.
public struct GainRamp: Equatable {
    /// Current smoothed gain in `0...1`.
    public private(set) var current: Float

    private var _target: Float

    /// Per-sample exponential smoothing coefficient in `0...1`.
    /// `1` means "jump to target immediately" (used when the sample rate is
    /// unusable).
    private let coefficient: Float

    /// Target gain in `0...1`. Values outside the range are clamped on set;
    /// NaN becomes `0` so a bad value can only ever silence audio, never blast it.
    public var target: Float {
        get { _target }
        set { _target = GainRamp.clampedGain(newValue) }
    }

    /// Creates a ramp whose current and target gain both start at `initial`.
    ///
    /// - Parameters:
    ///   - sampleRate: Sample rate in Hz used to scale the smoothing time.
    ///     Values `<= 0` or non-finite fall back to an immediate (step) gain
    ///     change rather than producing NaNs.
    ///   - smoothingTime: Time constant in seconds (default 30 ms).
    ///   - initial: Starting gain, clamped to `0...1`.
    public init(sampleRate: Double, smoothingTime: Double = 0.03, initial: Float = 1) {
        let clamped = GainRamp.clampedGain(initial)
        self.current = clamped
        self._target = clamped
        self.coefficient = GainRamp.coefficient(sampleRate: sampleRate, smoothingTime: smoothingTime)
    }

    /// Jumps the current gain to `value` (clamped to `0...1`) and sets the
    /// target to the same value. Use this when (re)starting a stream where an
    /// audible glide would be wrong.
    public mutating func reset(to value: Float) {
        let clamped = GainRamp.clampedGain(value)
        current = clamped
        _target = clamped
    }

    /// Multiplies `count` contiguous Float samples in place by the per-sample
    /// ramped gain, advancing the current gain toward `target`.
    ///
    /// `count <= 0` is a no-op. When `current == target` every sample is
    /// multiplied by exactly `current`.
    public mutating func process(_ samples: UnsafeMutablePointer<Float>, count: Int) {
        process(samples, count: count, stride: 1)
    }

    /// Strided in-place variant of ``process(_:count:)``.
    ///
    /// Reads `samples[0], samples[stride], ..., samples[(count - 1) * stride]`,
    /// leaving the other slots untouched. Useful for touching a single channel
    /// of an interleaved buffer, or any non-interleaved layout.
    public mutating func process(_ samples: UnsafeMutablePointer<Float>, count: Int, stride: Int) {
        guard count > 0, stride > 0 else { return }
        if current == _target {
            let gain = current
            var i = 0
            while i < count {
                samples[i * stride] *= gain
                i += 1
            }
            return
        }
        var gain = current
        let target = _target
        let coefficient = self.coefficient
        let immediate = coefficient >= 1
        var i = 0
        while i < count {
            if immediate {
                gain = target
            } else {
                gain += (target - gain) * coefficient
            }
            samples[i * stride] *= gain
            i += 1
        }
        current = gain
    }

    /// Copies-and-gains from `input` into `output`, advancing the ramp per
    /// sample. `input` and `output` may alias when the strides are equal.
    ///
    /// Reads `input[i * inputStride]` and writes `output[i * outputStride]` for
    /// `i in 0..<count`. No allocation; safe for a real-time callback.
    public mutating func process(
        input: UnsafePointer<Float>,
        output: UnsafeMutablePointer<Float>,
        count: Int,
        inputStride: Int = 1,
        outputStride: Int = 1
    ) {
        guard count > 0, inputStride > 0, outputStride > 0 else { return }
        if current == _target {
            let gain = current
            var i = 0
            while i < count {
                output[i * outputStride] = input[i * inputStride] * gain
                i += 1
            }
            return
        }
        var gain = current
        let target = _target
        let coefficient = self.coefficient
        let immediate = coefficient >= 1
        var i = 0
        while i < count {
            if immediate {
                gain = target
            } else {
                gain += (target - gain) * coefficient
            }
            output[i * outputStride] = input[i * inputStride] * gain
            i += 1
        }
        current = gain
    }

    // MARK: - Helpers

    /// Clamps to `0...1`; NaN maps to `0` (fail silent).
    @inline(__always)
    static func clampedGain(_ value: Float) -> Float {
        if value.isNaN { return 0 }
        if value <= 0 { return 0 }
        if value >= 1 { return 1 }
        return value
    }

    private static func coefficient(sampleRate: Double, smoothingTime: Double) -> Float {
        // An unusable rate or time constant means "no smoothing possible":
        // step straight to the target instead of dividing by zero / yielding NaN.
        guard sampleRate.isFinite, sampleRate > 0,
              smoothingTime.isFinite, smoothingTime > 0 else {
            return 1
        }
        let exponent = -1.0 / (sampleRate * smoothingTime)
        let value = 1.0 - exp(exponent)
        guard value.isFinite else { return 1 }
        if value >= 1 { return 1 }
        // If the coefficient underflows to zero in Float the gain would stall
        // forever; step immediately instead, which is the closest safe behavior.
        let coefficient = Float(value)
        return coefficient > 0 ? coefficient : 1
    }
}
