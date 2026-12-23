import Testing
@testable import MiniMixKit

@Suite("MicMonitorMath")
struct MicMonitorMathTests {
    @Test func clampGainBoundsAndNaN() {
        #expect(MicMonitorMath.clampGain(-0.5) == 0)
        #expect(MicMonitorMath.clampGain(0) == 0)
        #expect(MicMonitorMath.clampGain(0.42) == 0.42)
        #expect(MicMonitorMath.clampGain(1) == 1)
        #expect(MicMonitorMath.clampGain(2.5) == 1)
        #expect(MicMonitorMath.clampGain(.nan) == 0)
        #expect(MicMonitorMath.clampGain(.infinity) == 1)
        #expect(MicMonitorMath.clampGain(-.infinity) == 0)
    }

    @Test func effectiveGainMuteWins() {
        #expect(MicMonitorMath.effectiveGain(gain: 0.7, isMuted: false) == 0.7)
        #expect(MicMonitorMath.effectiveGain(gain: 0.7, isMuted: true) == 0)
        #expect(MicMonitorMath.effectiveGain(gain: 3, isMuted: false) == 1)
        #expect(MicMonitorMath.effectiveGain(gain: -1, isMuted: true) == 0)
    }

    @Test func peakLevelFromSamples() {
        #expect(MicMonitorMath.peakLevel([]) == 0)
        #expect(MicMonitorMath.peakLevel([0, 0, 0]) == 0)
        #expect(MicMonitorMath.peakLevel([0.5, -0.75, 0.25]) == 0.75)
        #expect(MicMonitorMath.peakLevel([-0.1, 0.9, 0.3]) == 0.9)
        #expect(MicMonitorMath.peakLevel([-2.0, 0.1]) == 1)
        #expect(MicMonitorMath.peakLevel([0.999, -0.999]) == 0.999)
    }

    @Test func smoothedLevelRisesWithAttack() {
        let first = MicMonitorMath.smoothedLevel(current: 0, target: 1)
        #expect(abs(first - MicMonitorMath.defaultAttack) < 0.0001)
        #expect(first > 0)
        #expect(MicMonitorMath.smoothedLevel(current: first, target: 1) > first)
    }

    @Test func smoothedLevelDecaysToZero() {
        var level: Float = 1
        var previous = level
        for _ in 0..<200 {
            level = MicMonitorMath.smoothedLevel(current: level, target: 0)
            #expect(level <= previous)
            previous = level
        }
        #expect(level == 0)
        #expect(MicMonitorMath.smoothedLevel(current: 0, target: 0) == 0)
    }

    @Test func smoothedLevelStaysInRange() {
        #expect(MicMonitorMath.smoothedLevel(current: -1, target: 2) <= 1)
        #expect(MicMonitorMath.smoothedLevel(current: -1, target: -1) == 0)
        #expect(MicMonitorMath.smoothedLevel(current: 5, target: 0.5) <= 1)
        #expect(MicMonitorMath.smoothedLevel(current: 0.5, target: 0.5) == 0.5)
        #expect(MicMonitorMath.smoothedLevel(current: .nan, target: .nan) == 0)
    }
}

@Suite("MicMonitorController state")
@MainActor
struct MicMonitorControllerStateTests {
    @Test func defaultsAreIdle() {
        let controller = MicMonitorController()
        #expect(controller.isMonitoring == false)
        #expect(controller.inputLevel == 0)
        #expect(controller.lastError == nil)
        #expect(controller.gain == 1)
        #expect(controller.isMuted == false)
        #expect(controller.estimatedLatency == nil)
    }

    @Test func gainIsClampedOnWrite() {
        let controller = MicMonitorController()
        controller.gain = 1.5
        #expect(controller.gain == 1)
        controller.gain = -0.25
        #expect(controller.gain == 0)
        controller.gain = 0.35
        #expect(controller.gain == 0.35)
        controller.isMuted = true
        #expect(controller.isMuted == true)
        #expect(controller.gain == 0.35)
        #expect(controller.isMonitoring == false)
        #expect(controller.estimatedLatency == nil)
    }

    @Test func stopIsIdempotentWhenIdle() {
        let controller = MicMonitorController()
        controller.stop()
        controller.stop()
        #expect(controller.isMonitoring == false)
        #expect(controller.inputLevel == 0)
        #expect(controller.lastError == nil)
        #expect(controller.estimatedLatency == nil)
    }

    @Test func errorDescriptions() {
        #expect(MicMonitorError.permissionDenied.errorDescription?.isEmpty == false)
        #expect(MicMonitorError.inputDeviceUnavailable.errorDescription?.isEmpty == false)
        #expect(MicMonitorError.engineStartFailed("boom").errorDescription?.contains("boom") == true)
        #expect(MicMonitorError.permissionDenied != MicMonitorError.inputDeviceUnavailable)
        #expect(MicMonitorError.engineStartFailed("a") == MicMonitorError.engineStartFailed("a"))
    }
}
