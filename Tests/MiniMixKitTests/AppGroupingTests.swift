import CoreAudio
import Testing
@testable import MiniMixKit

@Suite("AppGrouping")
struct AppGroupingTests {
    private func snapshot(
        _ objectID: AudioObjectID,
        _ pid: pid_t,
        _ bundleID: String,
        _ isRunningOutput: Bool
    ) -> ProcessSnapshot {
        ProcessSnapshot(objectID: objectID, pid: pid, bundleID: bundleID, isRunningOutput: isRunningOutput)
    }

    @Test func emptyInputProducesNoGroups() {
        #expect(AppGrouping.groups(from: []).isEmpty)
    }

    @Test func emptyBundleIDsAreDropped() {
        let snapshots = [
            snapshot(1, 100, "", true),
            snapshot(2, 101, "com.example.audio", false),
            snapshot(3, 102, "", false),
        ]
        let groups = AppGrouping.groups(from: snapshots)
        #expect(groups == [
            AppGrouping.Group(bundleID: "com.example.audio", processObjectIDs: [2], isPlaying: false)
        ])
    }

    @Test func onlyEmptyBundleIDsProducesNoGroups() {
        let snapshots = [
            snapshot(1, 100, "", true),
            snapshot(2, 101, "", false),
        ]
        #expect(AppGrouping.groups(from: snapshots).isEmpty)
    }

    @Test func sameBundleProcessesMergeWithAnyPlayingAndSortedUniqueIDs() {
        let snapshots = [
            snapshot(42, 100, "com.example.player", false),
            snapshot(7, 101, "com.example.player", true),
            snapshot(42, 102, "com.example.player", false),
            snapshot(15, 103, "com.example.player", false),
        ]
        let groups = AppGrouping.groups(from: snapshots)
        #expect(groups.count == 1)
        #expect(groups.first?.bundleID == "com.example.player")
        #expect(groups.first?.processObjectIDs == [7, 15, 42])
        #expect(groups.first?.isPlaying == true)
    }

    @Test func groupsAreSortedByBundleIDAscending() {
        let snapshots = [
            snapshot(10, 200, "com.example.zeta", false),
            snapshot(20, 201, "com.example.alpha", true),
            snapshot(30, 202, "com.example.middle", false),
            snapshot(40, 203, "com.example.alpha", false),
        ]
        let groups = AppGrouping.groups(from: snapshots)
        #expect(groups.map(\.bundleID) == [
            "com.example.alpha",
            "com.example.middle",
            "com.example.zeta",
        ])
        #expect(groups.map(\.processObjectIDs) == [[20, 40], [30], [10]])
        #expect(groups.map(\.isPlaying) == [true, false, false])
    }

    @Test func allIdleBundleIsNotPlaying() {
        let snapshots = [
            snapshot(3, 300, "com.example.idle", false),
            snapshot(1, 301, "com.example.idle", false),
        ]
        let groups = AppGrouping.groups(from: snapshots)
        #expect(groups == [
            AppGrouping.Group(bundleID: "com.example.idle", processObjectIDs: [1, 3], isPlaying: false)
        ])
    }
}
