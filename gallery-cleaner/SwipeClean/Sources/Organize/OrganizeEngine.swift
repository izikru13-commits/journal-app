import Photos
import SwiftUI
import UIKit

/// An album as shown while scanning: counts plus the last few photos for the card's thumbnail stack.
struct AlbumSummary: Identifiable, Equatable {
    let key: AlbumKey
    var title: String
    var count = 0
    var bytes: Int64 = 0
    var recent: [String] = []

    var id: String { key.id }
    var kind: AlbumKind { key.kind }
}

/// An album in the review screen. The user can remove photos, rename it, or leave it out.
struct ReviewAlbum: Identifiable, Equatable {
    let key: AlbumKey
    var title: String
    var ids: [String]
    var subtitle: String?
    var removed: Set<String> = []
    var included = true
    var renamed = false

    var id: String { key.id }
    var kind: AlbumKind { key.kind }
    var keptIDs: [String] { ids.filter { !removed.contains($0) } }
}

struct ScanStats: Equatable {
    var total = 0
    var scanned = 0
    var albums = 0
    var toDelete = 0
    var freeBytes: Int64 = 0
}

/// A thumbnail flying from the orb into its album card.
struct Flight: Identifiable {
    let id = UUID()
    let image: UIImage
    let key: AlbumKey
}

/// Runs a smart-organize scan: analyzes every photo (cached between runs), optionally asks Claude,
/// groups duplicates and trips, and publishes throttled live state for the animated scan screen.
@MainActor
final class OrganizeEngine: ObservableObject {
    enum Phase: Equatable { case idle, preparing, scanning, finishing, done }

    static let folderTitle = "סידור חכם"
    static let minAlbumSize = 2

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var stats = ScanStats()
    @Published private(set) var albums: [AlbumSummary] = []
    @Published private(set) var caption = ""
    @Published private(set) var orbit: [UIImage] = []
    @Published private(set) var flights: [Flight] = []
    @Published private(set) var notice: String?
    @Published private(set) var usingClaude = false
    @Published var review: [ReviewAlbum] = []
    @Published private(set) var unsortedCount = 0
    @Published private(set) var albumsCreated = false
    @Published private(set) var working = false
    @Published var message: String?
    /// Small previews for the album cards' thumbnail stacks while scanning.
    private(set) var previews: [String: UIImage] = [:]
    private(set) var assets: [String: PHAsset] = [:]

    let store: OrganizeStore
    private var task: Task<Void, Never>?

    private var order: [String] = []
    private var metas: [String: AssetMeta] = [:]
    private var analyses: [String: AssetAnalysis] = [:]
    private var pendingSave: [String: AssetAnalysis] = [:]
    private let duplicates = DuplicateIndex()
    private var trips: [Trip] = []
    private var tripOf: [String: String] = [:]
    private var tripTitles: [String: String] = [:]
    private var namingDone = true
    private var assignment: [String: AlbumKey] = [:]
    private var live: [AlbumKey: AlbumSummary] = [:]
    private var liveOrder: [AlbumKey] = []
    private var scanned = 0
    private var orbitBuffer: [UIImage] = []
    private var pendingFlight: Flight?
    private var pendingCaption: String?
    private var lastPublish = Date.distantPast
    private var lastFlight = Date.distantPast
    private var lastCaption = Date.distantPast
    private var claudeDisabled = false
    private var claudeFailures = 0

    init(store: OrganizeStore) {
        self.store = store
    }

    // MARK: - Control

    func start(useClaude: Bool) {
        guard phase == .idle else { return }
        let key = useClaude ? KeychainStore.apiKey : nil
        let classifier = key.map { ClaudeClassifier(apiKey: $0, model: store.data.claudeModel) }
        usingClaude = classifier != nil
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [weak self] in
            await self?.run(classifier: classifier)
        }
    }

    /// Stops scanning and shows the review for what was scanned so far (the rest is picked up next time).
    func stop() {
        task?.cancel()
    }

    func title(for key: AlbumKey) -> String {
        if key.kind == .trip, let id = key.tripID { return tripTitles[id] ?? AlbumKind.trip.title }
        return key.kind.title
    }

    func size(of id: String) -> Int64 { analyses[id]?.size ?? 0 }

    func bytes(of ids: [String]) -> Int64 { ids.reduce(0) { $0 + size(of: $1) } }

    // MARK: - Scan

    private func run(classifier: ClaudeClassifier?) async {
        phase = .preparing
        let loaded = await Task.detached(priority: .userInitiated) { OrganizeEngine.loadLibrary() }.value
        for (asset, meta) in loaded {
            assets[meta.id] = asset
            metas[meta.id] = meta
        }
        order = loaded.map { $0.1.id }
        store.pruneAnalyses(keeping: Set(order))
        analyses = store.data.analyses.filter { $0.value.version == AssetAnalysis.currentVersion }

        let points = loaded.compactMap { entry -> GeoPoint? in
            let m = entry.1
            guard let lat = m.latitude, let lon = m.longitude, let date = m.date else { return nil }
            return GeoPoint(id: m.id, latitude: lat, longitude: lon, date: date)
        }
        trips = TripClusterer.trips(points)
        for trip in trips {
            for id in trip.ids { tripOf[id] = trip.id }
        }
        refreshTripTitles()
        namingDone = trips.isEmpty
        let naming = Task { [weak self] in await self?.nameTrips() }

        phase = .scanning
        publish(force: true)
        await scan(classifier: classifier)

        phase = .finishing
        flushSaves()
        publish(force: true)
        // Place names are a nice-to-have: wait a few seconds at most.
        let deadline = Date().addingTimeInterval(6)
        while !namingDone && Date() < deadline && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        if !namingDone { naming.cancel() }
        buildReview()
        store.update {
            $0.lastRun = Date()
            $0.lastAlbumCount = review.filter { !$0.kind.isDeletion }.count
        }
        UIApplication.shared.isIdleTimerDisabled = false
        phase = .done
    }

    private struct WorkItem {
        let asset: PHAsset
        let meta: AssetMeta
        let cached: AssetAnalysis?
        let needsClaude: Bool
    }

    private struct WorkResult {
        let id: String
        var analysis: AssetAnalysis
        let preview: UIImage?
        var fresh: Bool
    }

    private struct ChunkResult {
        var items: [WorkResult]
        var claudeError: ClaudeError?
    }

    private func scan(classifier: ClaudeClassifier?) async {
        var index = 0
        // Claude needs full batches; on the device smaller chunks keep the live screen moving
        // (smallest in UI tests, where the scan is slowed down so a screenshot can catch it mid-way).
        let slowDown = AppEnvironment.isUITesting
        let chunkSize = classifier != nil ? ClaudeClassifier.batchSize : (slowDown ? 4 : 8)

        func nextChunk() -> [WorkItem]? {
            guard index < order.count else { return nil }
            let ids = order[index..<min(index + chunkSize, order.count)]
            index += chunkSize
            let wantClaude = classifier != nil && !claudeDisabled
            return ids.compactMap { id -> WorkItem? in
                guard let asset = assets[id], let meta = metas[id] else { return nil }
                let cached = analyses[id]
                return WorkItem(asset: asset, meta: meta, cached: cached, needsClaude: wantClaude && cached?.claude == nil)
            }
        }

        // Vision is CPU-heavy (CPU-only in the simulator). Leave a core for the UI, and run the work below the UI's
        // priority so the screen stays responsive; one worker in UI tests, where the CI machine is small.
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let workers = AppEnvironment.isUITesting ? 1 : max(1, min(3, cores - 1))

        await withTaskGroup(of: ChunkResult.self) { group in
            for _ in 0..<workers {
                guard let chunk = nextChunk() else { break }
                let c = claudeDisabled ? nil : classifier
                group.addTask(priority: .utility) { await OrganizeEngine.process(chunk, classifier: c, slowDown: slowDown) }
            }
            while let result = await group.next() {
                ingest(result)
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                guard let chunk = nextChunk() else { continue }
                let c = claudeDisabled ? nil : classifier
                group.addTask(priority: .utility) { await OrganizeEngine.process(chunk, classifier: c, slowDown: slowDown) }
            }
        }
    }

    private nonisolated static func process(_ items: [WorkItem], classifier: ClaudeClassifier?,
                                            slowDown: Bool) async -> ChunkResult {
        var results: [WorkResult] = []
        var jpegs: [(resultIndex: Int, data: Data)] = []
        for item in items {
            if Task.isCancelled { break }
            var analysis = item.cached
            var preview: UIImage?
            var jpeg: Data?
            if analysis == nil || item.needsClaude {
                if let image = loadImage(item.asset) {
                    if analysis == nil { analysis = analyze(image, meta: item.meta, asset: item.asset) }
                    preview = squareThumbnail(image, side: 96)
                    if item.needsClaude && classifier != nil {
                        jpeg = scaled(image, maxSide: ClaudeClassifier.thumbnailSide).jpegData(compressionQuality: 0.6)
                    }
                } else if analysis == nil {
                    // Couldn't load (e.g. iCloud offline). Version 0 means "retry next time".
                    var failed = AssetAnalysis()
                    failed.version = 0
                    failed.size = PhotoLibraryService.fileSize(of: item.asset)
                    analysis = failed
                }
            }
            if slowDown { try? await Task.sleep(nanoseconds: 400_000_000) }
            guard let analysis else { continue }
            results.append(WorkResult(id: item.meta.id, analysis: analysis, preview: preview, fresh: item.cached == nil))
            if let jpeg { jpegs.append((resultIndex: results.count - 1, data: jpeg)) }
        }

        var chunk = ChunkResult(items: results, claudeError: nil)
        if let classifier, !jpegs.isEmpty, !Task.isCancelled {
            do {
                let labels = try await classifier.classify(images: jpegs.map(\.data))
                for (batchIndex, entry) in jpegs.enumerated() {
                    guard let label = labels[batchIndex] else { continue }
                    chunk.items[entry.resultIndex].analysis.claude = label
                    chunk.items[entry.resultIndex].fresh = true
                }
            } catch let error as ClaudeError {
                chunk.claudeError = error
            } catch {
                chunk.claudeError = .network
            }
        }
        return chunk
    }

    private func ingest(_ chunk: ChunkResult) {
        if let error = chunk.claudeError {
            handleClaude(error)
        } else if chunk.items.contains(where: { $0.analysis.claude != nil }) {
            claudeFailures = 0
        }
        for item in chunk.items {
            analyses[item.id] = item.analysis
            if item.fresh && item.analysis.version == AssetAnalysis.currentVersion {
                pendingSave[item.id] = item.analysis
            }
            scanned += 1
            guard let meta = metas[item.id] else { continue }

            var changed: Set<String> = []
            if let fingerprint = item.analysis.fingerprint {
                changed = duplicates.insert(DuplicateCandidate(
                    id: item.id, fingerprint: fingerprint, isVideo: meta.isVideo, isScreenshot: meta.isScreenshot,
                    duration: meta.duration, isFavorite: meta.isFavorite, sharpness: item.analysis.sharpness,
                    contrast: item.analysis.contrast, pixels: meta.pixels, size: item.analysis.size))
            }
            let key = assign(item.id)
            for other in changed where other != item.id { assign(other) }

            if let preview = item.preview {
                remember(preview, id: item.id, key: key)
                let subject: String
                switch key.kind {
                case .duplicates: subject = duplicates.isLoser(item.id) ? "תמונה כפולה" : "תמונה מטושטשת"
                case .screenshots where item.analysis.claude == nil: subject = "צילום מסך"
                default: subject = CategoryMapper.caption(for: item.analysis)
                }
                pendingCaption = "\(subject) ← \(title(for: key))"
            }
        }
        if pendingSave.count >= 200 { flushSaves() }
        publish(force: false)
    }

    @discardableResult
    private func assign(_ id: String) -> AlbumKey {
        guard let meta = metas[id] else { return AlbumKey(.other) }
        let analysis = analyses[id]
        let key = AlbumAssigner.key(isScreenshot: meta.isScreenshot, isVideo: meta.isVideo, analysis: analysis,
                                    isDuplicateLoser: duplicates.isLoser(id), tripID: tripOf[id])
        let size = analysis?.size ?? 0
        if let old = assignment[id] {
            if old == key { return key }
            if var s = live[old] {
                s.count -= 1
                s.bytes -= size
                s.recent.removeAll { $0 == id }
                live[old] = s
            }
        }
        assignment[id] = key
        if live[key] == nil {
            live[key] = AlbumSummary(key: key, title: title(for: key))
            liveOrder.append(key)
        }
        live[key]?.count += 1
        live[key]?.bytes += size
        return key
    }

    private func remember(_ preview: UIImage, id: String, key: AlbumKey) {
        previews[id] = preview
        if var s = live[key] {
            s.recent.removeAll { $0 == id }
            s.recent.insert(id, at: 0)
            if s.recent.count > 3 { s.recent.removeLast(s.recent.count - 3) }
            live[key] = s
        }
        orbitBuffer.append(preview)
        if orbitBuffer.count > 24 { orbitBuffer.removeFirst(orbitBuffer.count - 24) }
        pendingFlight = Flight(image: preview, key: key)
    }

    private func isVisible(_ kind: AlbumKind, count: Int) -> Bool {
        if kind == .other { return false }
        return count >= (kind.isDeletion ? 1 : Self.minAlbumSize)
    }

    private func publish(force: Bool) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPublish) > 0.12 else { return }
        lastPublish = now

        let deletionKeys: [AlbumKey] = liveOrder.filter { $0.kind.isDeletion }
            .sorted { $0.kind == .duplicates && $1.kind != .duplicates }
        let otherKeys: [AlbumKey] = liveOrder.filter { !$0.kind.isDeletion }
        var visible: [AlbumSummary] = []
        for key in deletionKeys + otherKeys {
            if let summary = live[key], isVisible(summary.kind, count: summary.count) { visible.append(summary) }
        }
        albums = visible

        var toDelete = 0
        var freeBytes: Int64 = 0
        var albumCount = 0
        for summary in visible {
            if summary.kind.isDeletion {
                toDelete += summary.count
                freeBytes += summary.bytes
            } else {
                albumCount += 1
            }
        }
        stats = ScanStats(total: order.count, scanned: scanned, albums: albumCount,
                          toDelete: toDelete, freeBytes: freeBytes)

        let shown = Set(visible.flatMap(\.recent))
        previews = previews.filter { shown.contains($0.key) }
        orbit = orbitBuffer

        if let next = pendingCaption, now.timeIntervalSince(lastCaption) > 0.5 {
            caption = next
            pendingCaption = nil
            lastCaption = now
        }
        if let flight = pendingFlight, flights.count < 6, now.timeIntervalSince(lastFlight) > 0.18 {
            pendingFlight = nil
            lastFlight = now
            flights.append(flight)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 900_000_000)
                self?.flights.removeAll { $0.id == flight.id }
            }
        }
    }

    private func handleClaude(_ error: ClaudeError) {
        claudeFailures += 1
        switch error {
        case .badKey:
            claudeDisabled = true
            notice = "המפתח של Claude לא תקין – ממשיכים למיין על המכשיר"
        case .badRequest(let text):
            claudeDisabled = true
            notice = "Claude החזיר שגיאה (\(text)) – ממשיכים למיין על המכשיר"
        case .rateLimited:
            notice = "Claude עמוס כרגע – חלק מהתמונות ממוינות על המכשיר"
        case .server, .network:
            notice = "אין חיבור יציב ל-Claude – חלק מהתמונות ממוינות על המכשיר"
        case .refusal, .invalidResponse:
            break
        }
        if claudeFailures >= 4 && !claudeDisabled {
            claudeDisabled = true
            notice = "Claude לא זמין כרגע – ממשיכים למיין על המכשיר"
        }
    }

    private func flushSaves() {
        store.storeAnalyses(pendingSave)
        pendingSave = [:]
    }

    // MARK: - Trips

    private func refreshTripTitles() {
        var raw: [String: String] = [:]
        for trip in trips {
            if let place = store.data.placeNames[PlaceNamer.cacheKey(for: trip)] {
                raw[trip.id] = PlaceNamer.title(place: place)
            } else {
                raw[trip.id] = PlaceNamer.fallbackTitle(for: trip)
            }
        }
        tripTitles = PlaceNamer.disambiguate(raw, trips: trips)
        for key in liveOrder where key.kind == .trip {
            live[key]?.title = title(for: key)
        }
        for i in review.indices where review[i].kind == .trip && !review[i].renamed {
            review[i].title = title(for: review[i].key)
        }
    }

    private func nameTrips() async {
        defer { namingDone = true }
        for trip in trips {
            let key = PlaceNamer.cacheKey(for: trip)
            if store.data.placeNames[key] != nil { continue }
            if Task.isCancelled { return }
            if let place = await PlaceNamer.lookUpPlace(for: trip) {
                store.update { $0.placeNames[key] = place }
                refreshTripTitles()
                publish(force: true)
            }
            // Apple's geocoder is rate-limited; space the requests out.
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
    }

    // MARK: - Review

    private func buildReview() {
        var byKey: [AlbumKey: [String]] = [:]
        for id in order {
            guard let key = assignment[id] else { continue }
            byKey[key, default: []].append(id)
        }
        let tripStart = Dictionary(trips.map { ($0.id, $0.start) }, uniquingKeysWith: { first, _ in first })
        let keys = byKey.keys.filter { isVisible($0.kind, count: byKey[$0]?.count ?? 0) }
        let sorted = keys.sorted { a, b in
            func rank(_ k: AlbumKey) -> Int { k.kind == .duplicates ? 0 : k.kind == .junk ? 1 : k.kind == .trip ? 2 : 3 }
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            if a.kind == .trip && b.kind == .trip {
                return (tripStart[a.tripID ?? ""] ?? .distantPast) > (tripStart[b.tripID ?? ""] ?? .distantPast)
            }
            let ca = byKey[a]?.count ?? 0
            let cb = byKey[b]?.count ?? 0
            return ca != cb ? ca > cb : a.id < b.id
        }
        review = sorted.map { key in
            // Claude's "unnecessary" verdict is a judgment call: the user opts in to deleting it.
            ReviewAlbum(key: key, title: title(for: key), ids: byKey[key] ?? [], subtitle: subtitle(for: key),
                        included: key.kind != .junk)
        }
        let shown = review.reduce(0) { $0 + $1.ids.count }
        unsortedCount = max(0, assignment.count - shown)
    }

    private func subtitle(for key: AlbumKey) -> String? {
        switch key.kind {
        case .trip:
            guard let trip = trips.first(where: { $0.id == key.tripID }) else { return nil }
            let start = Format.date(trip.start)
            let end = Format.date(trip.end)
            return start == end ? start : "\(start) – \(end)"
        case .duplicates:
            return "עותקים כפולים ותמונות מטושטשות. התמונה הטובה מכל קבוצה נשמרת."
        case .junk:
            return "צילומים בטעות, מסכים שחורים וקודים חד-פעמיים, לפי Claude. לא נמחקים אלא אם תסמן את האלבום."
        default:
            return nil
        }
    }

    // MARK: - Applying

    var albumsToCreate: [ReviewAlbum] {
        review.filter { $0.included && !$0.kind.isDeletion && !$0.keptIDs.isEmpty }
    }

    var deletionIDs: [String] {
        review.filter { $0.kind.isDeletion && $0.included }.flatMap(\.keptIDs)
    }

    var deletionBytes: Int64 { bytes(of: deletionIDs) }

    func createAlbums(library: PhotoLibraryService) async {
        let requests = albumsToCreate.map { PhotoLibraryService.AlbumRequest(title: $0.title, ids: $0.keptIDs) }
        guard !requests.isEmpty else { return }
        working = true
        message = nil
        defer { working = false }
        if let result = await library.createAlbums(folderTitle: Self.folderTitle, folderID: store.data.folderID,
                                                   existing: store.data.createdAlbums, albums: requests) {
            store.update {
                $0.folderID = result.folderID
                $0.createdAlbums = result.albumIDs
            }
            albumsCreated = true
            Haptics.success()
        } else {
            message = "לא ניתן היה ליצור את האלבומים. נסו שוב."
        }
    }

    /// Deletes the suggested photos (iOS asks for confirmation). Returns the bytes freed, or nil.
    func deleteSuggested(library: PhotoLibraryService, progress: ProgressStore) async -> Int64? {
        let ids = deletionIDs
        guard !ids.isEmpty else { return nil }
        let bytes = deletionBytes
        working = true
        message = nil
        defer { working = false }
        guard await library.delete(ids: ids) else {
            message = "המחיקה בוטלה. שום דבר לא נמחק."
            return nil
        }
        progress.deletionsCommitted(ids, bytes: bytes)
        store.update { d in
            for id in ids { d.analyses[id] = nil }
        }
        for i in review.indices where review[i].kind.isDeletion {
            review[i].ids = []
        }
        Haptics.success()
        return bytes
    }

    // MARK: - Photo loading (background)

    nonisolated static func loadLibrary() -> [(PHAsset, AssetMeta)] {
        let result = PhotoLibraryService.fetch(category: .all, newestFirst: true)
        var list: [(PHAsset, AssetMeta)] = []
        list.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            let coordinate = asset.location?.coordinate
            let meta = AssetMeta(id: asset.localIdentifier,
                                 isVideo: asset.mediaType == .video,
                                 isScreenshot: asset.mediaSubtypes.contains(.photoScreenshot),
                                 isFavorite: asset.isFavorite,
                                 pixelWidth: asset.pixelWidth,
                                 pixelHeight: asset.pixelHeight,
                                 duration: asset.duration,
                                 date: asset.creationDate,
                                 latitude: coordinate?.latitude,
                                 longitude: coordinate?.longitude)
            list.append((asset, meta))
        }
        return list
    }

    /// A ≤512 px, upright copy of the photo (a video's poster frame for videos).
    nonisolated static func loadImage(_ asset: PHAsset) -> CGImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let loaded = Box<UIImage?>(nil)
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 512, height: 512),
                                              contentMode: .aspectFit, options: options) { image, _ in
            loaded.value = image
        }
        guard let image = loaded.value else { return nil }
        if image.imageOrientation == .up, let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }.cgImage
    }

    nonisolated static func analyze(_ image: CGImage, meta: AssetMeta, asset: PHAsset) -> AssetAnalysis {
        var a = AssetAnalysis()
        a.fingerprint = ImageMetrics.fingerprint(image)
        if let s = ImageMetrics.sharpness(image) {
            a.sharpness = s.sharpness
            a.contrast = s.contrast
        }
        let vision = VisionAnalyzer.analyze(image, isVideo: meta.isVideo)
        a.labels = vision.labels
        a.faces = vision.faces
        a.textRegions = vision.textRegions
        a.onDevice = CategoryMapper.category(for: vision)
        a.size = PhotoLibraryService.fileSize(of: asset)
        return a
    }

    /// A centered, aspect-filled square crop (for the orbit, flights and album card stacks).
    nonisolated static func squareThumbnail(_ image: CGImage, side: CGFloat) -> UIImage {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let scale = side / max(1, min(w, h))
        let drawn = CGSize(width: w * scale, height: h * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(x: (side - drawn.width) / 2, y: (side - drawn.height) / 2,
                                                    width: drawn.width, height: drawn.height))
        }
    }

    nonisolated static func scaled(_ image: CGImage, maxSide: CGFloat) -> UIImage {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let s = min(1, maxSide / max(w, h))
        let size = CGSize(width: max(1, (w * s).rounded()), height: max(1, (h * s).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
