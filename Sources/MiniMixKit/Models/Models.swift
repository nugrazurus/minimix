import AppKit
import CoreAudio
import Foundation

/// An application that currently owns (or owned) Core Audio process objects.
/// Identity is the bundle identifier so helper processes group under one app.
public struct AudioApp: Identifiable, Equatable {
    public let bundleID: String
    public let name: String
    public let icon: NSImage?
    public let processObjectIDs: [AudioObjectID]
    public let isPlaying: Bool

    public var id: String { bundleID }

    public init(
        bundleID: String,
        name: String,
        icon: NSImage? = nil,
        processObjectIDs: [AudioObjectID],
        isPlaying: Bool
    ) {
        self.bundleID = bundleID
        self.name = name
        self.icon = icon
        self.processObjectIDs = processObjectIDs
        self.isPlaying = isPlaying
    }

    public static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        lhs.bundleID == rhs.bundleID
            && lhs.name == rhs.name
            && lhs.processObjectIDs == rhs.processObjectIDs
            && lhs.isPlaying == rhs.isPlaying
    }
}

public struct AudioOutputDevice: Identifiable, Equatable, Hashable {
    public let uid: String
    public let name: String

    public var id: String { uid }

    public init(uid: String, name: String) {
        self.uid = uid
        self.name = name
    }
}

public struct MicInputDevice: Identifiable, Equatable, Hashable {
    public let uid: String
    public let name: String
    public let hasHardwareVolume: Bool

    public var id: String { uid }

    public init(uid: String, name: String, hasHardwareVolume: Bool) {
        self.uid = uid
        self.name = name
        self.hasHardwareVolume = hasHardwareVolume
    }
}

/// TCC state for "Screen & System Audio Recording", used for app audio taps.
/// There is no public preflight API; `notRequested` also covers "not yet known".
public enum AudioCapturePermissionState: Equatable {
    case notRequested
    case granted
    case denied
}
