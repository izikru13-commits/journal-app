import Foundation

/// What smart organize remembers between runs: per-photo analysis (so re-runs are fast and
/// don't pay Claude twice), trip names, settings, and the albums it already created in Photos.
struct OrganizeData: Codable {
    var analyses: [String: AssetAnalysis] = [:]
    /// Place-name cache keyed by `PlaceNamer.cacheKey`.
    var placeNames: [String: String] = [:]
    var useClaude = false
    var claudeModel: ClaudeModel = .opus
    /// Album title → PHAssetCollection localIdentifier, for albums created in Photos.
    var createdAlbums: [String: String] = [:]
    /// The "סידור חכם" folder in Photos.
    var folderID: String?
    var lastRun: Date?
    var lastAlbumCount = 0

    init() {}

    enum CodingKeys: String, CodingKey {
        case analyses, placeNames, useClaude, claudeModel, createdAlbums, folderID, lastRun, lastAlbumCount
    }

    // Tolerant decoding: a missing or unknown field never wipes the cache.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = OrganizeData()
        analyses = (try? c.decodeIfPresent([String: AssetAnalysis].self, forKey: .analyses)) ?? d.analyses
        placeNames = (try? c.decodeIfPresent([String: String].self, forKey: .placeNames)) ?? d.placeNames
        useClaude = (try? c.decodeIfPresent(Bool.self, forKey: .useClaude)) ?? d.useClaude
        claudeModel = (try? c.decodeIfPresent(ClaudeModel.self, forKey: .claudeModel)) ?? d.claudeModel
        createdAlbums = (try? c.decodeIfPresent([String: String].self, forKey: .createdAlbums)) ?? d.createdAlbums
        folderID = (try? c.decodeIfPresent(String.self, forKey: .folderID)) ?? d.folderID
        lastRun = (try? c.decodeIfPresent(Date.self, forKey: .lastRun)) ?? d.lastRun
        lastAlbumCount = (try? c.decodeIfPresent(Int.self, forKey: .lastAlbumCount)) ?? d.lastAlbumCount
    }
}

@MainActor
final class OrganizeStore: ObservableObject {
    @Published private(set) var data: OrganizeData

    private let fileURL: URL
    private let saveQueue = DispatchQueue(label: "swipeclean.organize.save", qos: .utility)

    nonisolated static var defaultURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("organize.json")
    }

    init(fileURL: URL = OrganizeStore.defaultURL, startFresh: Bool = false) {
        self.fileURL = fileURL
        if startFresh { try? FileManager.default.removeItem(at: fileURL) }
        if let raw = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(OrganizeData.self, from: raw) {
            data = decoded
        } else {
            data = OrganizeData()
        }
    }

    private func save() {
        let snapshot = data
        let url = fileURL
        saveQueue.async {
            if let raw = try? JSONEncoder().encode(snapshot) {
                try? raw.write(to: url, options: .atomic)
            }
        }
    }

    /// Blocks until pending writes hit disk (used by tests).
    func waitForSave() {
        saveQueue.sync {}
    }

    func update(_ change: (inout OrganizeData) -> Void) {
        change(&data)
        save()
    }

    /// Adds freshly analyzed photos to the cache.
    func storeAnalyses(_ new: [String: AssetAnalysis]) {
        guard !new.isEmpty else { return }
        update { $0.analyses.merge(new) { _, latest in latest } }
    }

    /// Drops cache entries for photos that are no longer in the library.
    func pruneAnalyses(keeping ids: Set<String>) {
        let stale = data.analyses.keys.filter { !ids.contains($0) }
        guard !stale.isEmpty else { return }
        update { d in
            for id in stale { d.analyses[id] = nil }
        }
    }
}
