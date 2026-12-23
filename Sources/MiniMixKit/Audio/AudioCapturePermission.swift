import CoreFoundation
import Foundation

/// Access to the TCC "Screen & System Audio Recording" permission used by process taps
/// (`kTCCServiceAudioCapture`).
///
/// There is no public preflight/request API for audio taps. TCC.framework still exports
/// `TCCAccessPreflight` and `TCCAccessRequest`, so they are resolved dynamically here to
/// avoid creating a muting tap before access is granted (which would silently silence the
/// tapped app).
public enum AudioCapturePermission {
    private typealias PreflightFn = @convention(c) (CFString, CFDictionary?) -> Int32
    // `@escaping` is required: TCC copies the block and calls it asynchronously after
    // `TCCAccessRequest` has returned. Without it Swift stack-allocates the closure and
    // traps with "non-escaping closure has escaped" when TCC invokes it.
    private typealias RequestFn = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void

    private static let service = "kTCCServiceAudioCapture" as CFString

    private static let functions: (preflight: PreflightFn, request: RequestFn)? = {
        let paths = [
            "/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC",
            "/System/Library/PrivateFrameworks/TCC.framework/TCC",
        ]
        for path in paths {
            guard let handle = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { continue }
            guard let preflightSymbol = dlsym(handle, "TCCAccessPreflight"),
                  let requestSymbol = dlsym(handle, "TCCAccessRequest") else { continue }
            let preflight = unsafeBitCast(preflightSymbol, to: PreflightFn.self)
            let request = unsafeBitCast(requestSymbol, to: RequestFn.self)
            return (preflight, request)
        }
        return nil
    }()

    /// TCC preflight without prompting: 0 = granted, 1 = denied, 2 = not determined.
    /// Anything other than granted maps to `.notRequested` unless TCC explicitly says denied.
    public static func preflight() -> AudioCapturePermissionState {
        guard let functions else { return .notRequested }
        switch functions.preflight(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .notRequested
        }
    }

    /// Requests access, showing the system prompt when needed.
    /// Returns `.notRequested` only when the TCC helpers are unavailable; callers may then
    /// fall back to letting the first tap creation trigger the system prompt.
    public static func request() async -> AudioCapturePermissionState {
        if preflight() == .granted { return .granted }
        guard let requestFn = functions?.request else { return .notRequested }
        let granted: Bool = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            requestFn(service, nil) { ok in
                continuation.resume(returning: ok)
            }
        }
        return granted ? .granted : .denied
    }
}
