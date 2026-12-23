import CoreAudio
import Foundation
import Testing
@testable import MiniMixKit

@Suite("AppVisibility")
struct AppVisibilityTests {
    private func app(_ bundleID: String, _ name: String = "", ids: [AudioObjectID], playing: Bool = true) -> AudioApp {
        AudioApp(bundleID: bundleID, name: name.isEmpty ? bundleID : name, icon: nil, processObjectIDs: ids, isPlaying: playing)
    }

    private func regular(_ bundleID: String, _ name: String) -> RunningAppInfo {
        RunningAppInfo(bundleID: bundleID, name: name, icon: nil)
    }

    @Test func onlyPlayingAppsAreShown() {
        let regularApps = [
            "com.example.music": regular("com.example.music", "Music Player"),
            "com.example.idle": regular("com.example.idle", "Idle App"),
        ]
        let apps = [
            app("com.example.music", ids: [1, 2], playing: true),
            app("com.example.idle", ids: [3], playing: false),
        ]
        let visible = AppVisibility.visibleApps(from: apps, regularApps: regularApps)
        #expect(visible.map(\.bundleID) == ["com.example.music"])
        #expect(visible.first?.isPlaying == true)
        #expect(visible.first?.processObjectIDs == [1, 2])
        #expect(visible.first?.name == "Music Player")
    }

    @Test func daemonsAndAccessoryAgentsAreHidden() {
        let regularApps = ["com.example.player": regular("com.example.player", "Player")]
        let apps = [
            app("com.example.player", ids: [1]),
            app("com.apple.controlcenter", ids: [2]),
            app("com.logi.cp-dev-mgr", ids: [3]),
            app("com.apple.universalaccessd", ids: [4]),
        ]
        let visible = AppVisibility.visibleApps(from: apps, regularApps: regularApps)
        #expect(visible.map(\.bundleID) == ["com.example.player"])
    }

    @Test func regularAppleAppsStayVisible() {
        let regularApps = [
            "com.apple.Music": regular("com.apple.Music", "Music"),
            "com.apple.Safari": regular("com.apple.Safari", "Safari"),
            "com.spotify.client": regular("com.spotify.client", "Spotify"),
        ]
        let apps = [
            app("com.apple.Music", ids: [10]),
            app("com.apple.Safari", ids: [11]),
            app("com.spotify.client", ids: [12]),
        ]
        let visible = AppVisibility.visibleApps(from: apps, regularApps: regularApps)
        #expect(Set(visible.map(\.bundleID)) == ["com.apple.Music", "com.apple.Safari", "com.spotify.client"])
        // Sorted by display name.
        #expect(visible.map(\.name) == ["Music", "Safari", "Spotify"])
    }

    @Test func helperProcessesFoldIntoParentApp() {
        let regularApps = [
            "com.microsoft.teams2": regular("com.microsoft.teams2", "Microsoft Teams"),
            "com.microsoft.teams2x": regular("com.microsoft.teams2x", "Teams X"),
        ]
        let apps = [
            app("com.microsoft.teams2", ids: [20]),
            app("com.microsoft.teams2.helper", ids: [21, 22]),
            app("com.microsoft.teams2.modulehost", ids: [23]),
        ]
        let visible = AppVisibility.visibleApps(from: apps, regularApps: regularApps)
        #expect(visible.count == 1)
        #expect(visible.first?.bundleID == "com.microsoft.teams2")
        #expect(visible.first?.name == "Microsoft Teams")
        #expect(visible.first?.processObjectIDs == [20, 21, 22, 23])
    }

    @Test func helperOnlyOutputStillProducesParentRow() {
        let regularApps = ["com.google.Chrome": regular("com.google.Chrome", "Google Chrome")]
        let apps = [app("com.google.Chrome.helper", ids: [31])]
        let visible = AppVisibility.visibleApps(from: apps, regularApps: regularApps)
        #expect(visible.count == 1)
        #expect(visible.first?.bundleID == "com.google.Chrome")
        #expect(visible.first?.name == "Google Chrome")
        #expect(visible.first?.processObjectIDs == [31])
    }

    @Test func helperWithNoRegularParentIsDropped() {
        let regularApps = ["com.example.other": regular("com.example.other", "Other")]
        let apps = [
            app("com.microsoft.edgemac.helper", ids: [40]),
            app("com.orphan.helper", ids: [41]),
        ]
        #expect(AppVisibility.visibleApps(from: apps, regularApps: regularApps).isEmpty)
    }

    @Test func longestPrefixWins() {
        let regularApps = [
            "com.microsoft.teams2": regular("com.microsoft.teams2", "Teams"),
            "com.microsoft.teams2x": regular("com.microsoft.teams2x", "Teams X"),
        ]
        let apps = [app("com.microsoft.teams2x.helper", ids: [50])]
        let visible = AppVisibility.visibleApps(from: apps, regularApps: regularApps)
        #expect(visible.map(\.bundleID) == ["com.microsoft.teams2x"])
        #expect(visible.map(\.name) == ["Teams X"])
    }

    @Test func prefixMustBeDotDelimited() {
        let regularApps = ["com.example.app": regular("com.example.app", "App")]
        #expect(AppVisibility.ownerBundleID(for: "com.example.apphelper", regularApps: regularApps) == nil)
        #expect(AppVisibility.ownerBundleID(for: "com.example.app.helper", regularApps: regularApps) == "com.example.app")
        #expect(AppVisibility.ownerBundleID(for: "", regularApps: regularApps) == nil)
    }

    @Test func duplicateProcessIDsAreDedupedAndSorted() {
        let regularApps = ["com.example.app": regular("com.example.app", "App")]
        let apps = [
            app("com.example.app", ids: [9, 3]),
            app("com.example.app.helper", ids: [3, 7]),
        ]
        let visible = AppVisibility.visibleApps(from: apps, regularApps: regularApps)
        #expect(visible.first?.processObjectIDs == [3, 7, 9])
    }
}
