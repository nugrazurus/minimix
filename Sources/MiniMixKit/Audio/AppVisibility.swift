import AppKit
import CoreAudio
import Foundation

/// Name/icon for a running regular (Dock-visible) app.
public struct RunningAppInfo {
    public let bundleID: String
    public let name: String
    public let icon: NSImage?

    public init(bundleID: String, name: String, icon: NSImage?) {
        self.bundleID = bundleID
        self.name = name
        self.icon = icon
    }
}

/// Decides which audio process groups deserve a slider in the UI.
///
/// Rules:
/// 1. Only apps currently producing output (`isPlaying`) are shown.
/// 2. Only regular (Dock-visible, `activationPolicy == .regular`) apps are shown. This hides
///    system daemons/agents (Control Center, PowerChime, universalaccessd, …) and accessory
///    helpers (Logi Options+, Teams WebView helpers, …), while keeping regular Apple apps
///    such as Music or Safari.
/// 3. Helper processes whose bundle ID is not itself a regular app are folded into the
///    running regular app with the longest dot-delimited bundle-ID prefix (e.g.
///    `com.microsoft.teams2.helper` → `com.microsoft.teams2`). Helpers with no such parent
///    are hidden.
public enum AppVisibility {
    /// Regular (Dock-visible) apps keyed by bundle identifier.
    @MainActor
    public static func runningRegularApps() -> [String: RunningAppInfo] {
        var result: [String: RunningAppInfo] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { continue }
            let name = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
            result[bundleID] = RunningAppInfo(
                bundleID: bundleID,
                name: (name?.isEmpty == false) ? name! : bundleID,
                icon: app.icon
            )
        }
        return result
    }

    /// Resolves the visible row owner for a process bundle ID, or nil when it should be hidden.
    public static func ownerBundleID(for bundleID: String, regularApps: [String: RunningAppInfo]) -> String? {
        guard !bundleID.isEmpty else { return nil }
        if regularApps[bundleID] != nil { return bundleID }
        var best: String?
        for candidate in regularApps.keys where bundleID.hasPrefix(candidate + ".") {
            if best == nil || candidate.count > best!.count {
                best = candidate
            }
        }
        return best
    }

    /// Filters and merges monitor output into user-facing rows (playing apps only).
    public static func visibleApps(
        from apps: [AudioApp],
        regularApps: [String: RunningAppInfo]
    ) -> [AudioApp] {
        struct Accumulator {
            var processIDs: Set<AudioObjectID> = []
            var source: AudioApp
        }
        var byOwner: [String: Accumulator] = [:]

        for app in apps where app.isPlaying {
            guard let owner = ownerBundleID(for: app.bundleID, regularApps: regularApps) else { continue }
            if var existing = byOwner[owner] {
                existing.processIDs.formUnion(app.processObjectIDs)
                byOwner[owner] = existing
            } else {
                byOwner[owner] = Accumulator(processIDs: Set(app.processObjectIDs), source: app)
            }
        }

        let rows: [AudioApp] = byOwner.map { owner, value in
            let info = regularApps[owner]
            let sourceIsOwner = value.source.bundleID == owner
            return AudioApp(
                bundleID: owner,
                name: info?.name ?? (sourceIsOwner ? value.source.name : owner),
                icon: info?.icon ?? (sourceIsOwner ? value.source.icon : nil),
                processObjectIDs: value.processIDs.sorted(),
                isPlaying: true
            )
        }
        return rows.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.bundleID < rhs.bundleID
        }
    }
}
