import XCTest
@testable import SwipeClean

final class OrganizeStoreTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("organize-\(UUID().uuidString).json")
    }

    @MainActor
    func testSettingsAndCacheSurviveRelaunch() throws {
        let url = tempURL()
        let store = OrganizeStore(fileURL: url, startFresh: true)
        var analysis = AssetAnalysis()
        analysis.fingerprint = ImageFingerprint(words: Array(repeating: .max, count: 8), red: 1, green: 2, blue: 3)
        analysis.labels = ["dog"]
        analysis.onDevice = .pets
        analysis.size = 1234
        analysis.claude = ClaudeLabel(category: .pets, junk: false, caption: "כלב")
        store.storeAnalyses(["a": analysis])
        store.update {
            $0.useClaude = true
            $0.claudeModel = .haiku
            $0.placeNames["37.9,23.7,0"] = "אתונה"
            $0.createdAlbums["טיול · אתונה"] = "album-id"
            $0.folderID = "folder-id"
        }
        store.waitForSave()

        let reloaded = OrganizeStore(fileURL: url)
        XCTAssertEqual(reloaded.data.analyses["a"], analysis)
        XCTAssertTrue(reloaded.data.useClaude)
        XCTAssertEqual(reloaded.data.claudeModel, .haiku)
        XCTAssertEqual(reloaded.data.placeNames["37.9,23.7,0"], "אתונה")
        XCTAssertEqual(reloaded.data.createdAlbums["טיול · אתונה"], "album-id")
        XCTAssertEqual(reloaded.data.folderID, "folder-id")
    }

    @MainActor
    func testTolerantDecodingKeepsWhatItCan() throws {
        let url = tempURL()
        try Data(#"{"useClaude": true, "analyses": 5, "somethingNew": [1, 2]}"#.utf8).write(to: url)
        let store = OrganizeStore(fileURL: url)
        XCTAssertTrue(store.data.useClaude)
        XCTAssertTrue(store.data.analyses.isEmpty)
        XCTAssertEqual(store.data.claudeModel, .opus)
    }

    @MainActor
    func testPruneDropsDeletedPhotos() {
        let store = OrganizeStore(fileURL: tempURL(), startFresh: true)
        store.storeAnalyses(["keep": AssetAnalysis(), "gone": AssetAnalysis()])
        store.pruneAnalyses(keeping: ["keep"])
        XCTAssertEqual(Set(store.data.analyses.keys), ["keep"])
    }

    @MainActor
    func testResetForgetsPhotosButKeepsSettingsAndAlbums() {
        let store = OrganizeStore(fileURL: tempURL(), startFresh: true)
        store.storeAnalyses(["a": AssetAnalysis()])
        store.update {
            $0.placeNames["k"] = "אתונה"
            $0.lastRun = Date()
            $0.lastAlbumCount = 4
            $0.useClaude = true
            $0.claudeModel = .haiku
            $0.createdAlbums["טיול · אתונה"] = "album-id"
            $0.folderID = "folder-id"
        }
        store.resetCache()
        XCTAssertTrue(store.data.analyses.isEmpty)
        XCTAssertTrue(store.data.placeNames.isEmpty)
        XCTAssertNil(store.data.lastRun)
        XCTAssertEqual(store.data.lastAlbumCount, 0)
        XCTAssertTrue(store.data.useClaude)
        XCTAssertEqual(store.data.claudeModel, .haiku)
        XCTAssertEqual(store.data.createdAlbums["טיול · אתונה"], "album-id", "a later run must top up, not duplicate")
        XCTAssertEqual(store.data.folderID, "folder-id")
    }

    @MainActor
    func testCacheFileIsExcludedFromBackup() throws {
        let url = tempURL()
        let store = OrganizeStore(fileURL: url, startFresh: true)
        store.update { $0.useClaude = true }
        store.waitForSave()
        let values = try url.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    @MainActor
    func testStartFreshWipesTheFile() {
        let url = tempURL()
        let store = OrganizeStore(fileURL: url, startFresh: true)
        store.update { $0.useClaude = true }
        store.waitForSave()
        XCTAssertFalse(OrganizeStore(fileURL: url, startFresh: true).data.useClaude)
    }
}
