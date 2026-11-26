import XCTest
@testable import SwipeClean

final class DuplicateIndexTests: XCTestCase {
    private let base: [UInt64] = [0x0123_4567_89AB_CDEF, 0xFEDC_BA98_7654_3210, 0x0F0F_0F0F_0F0F_0F0F, 0xF0F0_F0F0_F0F0_F0F0,
                                  0xAAAA_AAAA_AAAA_AAAA, 0x5555_5555_5555_5555, 0x1234_1234_1234_1234, 0x4321_4321_4321_4321]

    private func fp(flipping bits: Int = 0, gray: UInt8 = 100, words: [UInt64]? = nil) -> ImageFingerprint {
        var w = words ?? base
        for i in 0..<bits { w[i % w.count] ^= UInt64(1) << UInt64(i) }
        return ImageFingerprint(words: w, red: gray, green: gray, blue: gray)
    }

    private func candidate(_ id: String, _ fingerprint: ImageFingerprint, pixels: Int = 1_000_000,
                           sharpness: Double = 1, favorite: Bool = false, video: Bool = false,
                           screenshot: Bool = false, duration: Double = 0, contrast: Double = 40) -> DuplicateCandidate {
        DuplicateCandidate(id: id, fingerprint: fingerprint, isVideo: video, isScreenshot: screenshot,
                           duration: duration, isFavorite: favorite, sharpness: sharpness, contrast: contrast,
                           pixels: pixels, size: Int64(pixels))
    }

    func testNearIdenticalPhotosGroupAndKeepTheBiggest() {
        let index = DuplicateIndex()
        XCTAssertEqual(index.insert(candidate("small", fp(), pixels: 1_000_000)), [])
        let changed = index.insert(candidate("big", fp(flipping: 3), pixels: 4_000_000))
        XCTAssertEqual(changed, ["small"], "the earlier photo becomes the duplicate")
        XCTAssertEqual(index.losers, ["small"])
        XCTAssertEqual(index.groups, [["big", "small"]])

        XCTAssertEqual(index.insert(candidate("tiny", fp(flipping: 5), pixels: 200_000)), ["tiny"])
        XCTAssertEqual(index.losers, ["small", "tiny"])
    }

    func testSharperWinsWhenSameSize() {
        let index = DuplicateIndex()
        index.insert(candidate("blurry", fp(), sharpness: 0.3))
        index.insert(candidate("sharp", fp(flipping: 2), sharpness: 1.4))
        XCTAssertEqual(index.losers, ["blurry"])
    }

    func testFavoriteIsAlwaysKept() {
        let index = DuplicateIndex()
        index.insert(candidate("fav", fp(), pixels: 500_000, favorite: true))
        index.insert(candidate("big", fp(flipping: 1), pixels: 9_000_000))
        XCTAssertEqual(index.losers, ["big"])
    }

    func testDifferentPhotosAreNotGrouped() {
        let index = DuplicateIndex()
        index.insert(candidate("a", fp()))
        index.insert(candidate("b", fp(flipping: 40)))
        index.insert(candidate("c", fp(words: base.map { ~$0 })))
        XCTAssertTrue(index.losers.isEmpty)
        XCTAssertTrue(index.groups.isEmpty)
    }

    func testDifferentColorsAreNotGrouped() {
        let index = DuplicateIndex()
        index.insert(candidate("a", fp(gray: 100)))
        index.insert(candidate("b", fp(gray: 140)))
        XCTAssertTrue(index.losers.isEmpty)
    }

    func testVideosNeedTheSameLength() {
        let index = DuplicateIndex()
        index.insert(candidate("v1", fp(), video: true, duration: 10))
        index.insert(candidate("v2", fp(), video: true, duration: 30))
        index.insert(candidate("photo", fp()))
        XCTAssertTrue(index.losers.isEmpty, "different durations and a photo never match a video")
        index.insert(candidate("v3", fp(flipping: 1), pixels: 2_000_000, video: true, duration: 10.4))
        XCTAssertEqual(index.losers, ["v1"])
    }

    func testScreenshotsOnlyMatchExactCopies() {
        let index = DuplicateIndex()
        index.insert(candidate("s1", fp(), screenshot: true))
        index.insert(candidate("s2", fp(flipping: 6), screenshot: true))
        XCTAssertTrue(index.losers.isEmpty, "similar-looking screenshots are different screenshots")
        index.insert(candidate("s3", fp(), screenshot: true))
        XCTAssertEqual(index.losers.count, 1)
    }

    func testFlatFramesAreIgnored() {
        let index = DuplicateIndex()
        index.insert(candidate("dark1", fp(), contrast: 2))
        index.insert(candidate("dark2", fp(), contrast: 2))
        XCTAssertTrue(index.losers.isEmpty)
    }
}

final class TripClustererTests: XCTestCase {
    private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        var c = DateComponents()
        c.year = y; c.month = m; c.day = d; c.hour = hour
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    private func telAviv(_ n: Int) -> [GeoPoint] {
        (0..<n).map { GeoPoint(id: "tlv\($0)", latitude: 32.08 + Double($0) * 0.002, longitude: 34.78, date: date(2024, 1, 1 + $0)) }
    }

    func testHomeIsTheMostPhotographedArea() throws {
        let points = telAviv(8) + [GeoPoint(id: "ath", latitude: 37.97, longitude: 23.72, date: date(2024, 7, 1))]
        let home = try XCTUnwrap(TripClusterer.home(points))
        XCTAssertEqual(home.latitude, 32.087, accuracy: 0.01)
        XCTAssertEqual(home.longitude, 34.78, accuracy: 0.01)
    }

    func testTripsAreSplitByGapsAndBigJumps() {
        var points = telAviv(10)
        // Athens in July (3 days) and again in September → two trips.
        points += (0..<3).map { GeoPoint(id: "athJul\($0)", latitude: 37.97, longitude: 23.72, date: date(2024, 7, 10 + $0)) }
        points += (0..<3).map { GeoPoint(id: "athSep\($0)", latitude: 37.98, longitude: 23.73, date: date(2024, 9, 1 + $0)) }
        // Rome then straight on to Paris (> 800 km): Rome has only 2 photos, so only Paris counts.
        points += [GeoPoint(id: "rome0", latitude: 41.90, longitude: 12.50, date: date(2024, 10, 5)),
                   GeoPoint(id: "rome1", latitude: 41.89, longitude: 12.49, date: date(2024, 10, 6))]
        points += (0..<3).map { GeoPoint(id: "paris\($0)", latitude: 48.86, longitude: 2.35, date: date(2024, 10, 7, hour: 10 + $0)) }

        let trips = TripClusterer.trips(points.shuffled())
        XCTAssertEqual(trips.map(\.ids), [["athJul0", "athJul1", "athJul2"],
                                          ["athSep0", "athSep1", "athSep2"],
                                          ["paris0", "paris1", "paris2"]])
        XCTAssertLessThan(trips[0].spreadKm, 60, "a compact trip is named after its city")
    }

    func testNoTripsWithTooFewLocations() {
        let points = [GeoPoint(id: "a", latitude: 32.08, longitude: 34.78, date: date(2024, 1, 1)),
                      GeoPoint(id: "b", latitude: 37.97, longitude: 23.72, date: date(2024, 7, 1)),
                      GeoPoint(id: "c", latitude: 37.97, longitude: 23.72, date: date(2024, 7, 2))]
        XCTAssertTrue(TripClusterer.trips(points).isEmpty)
    }

    func testSameNamedTripsGetTheirYear() {
        let t1 = Trip(id: "1", ids: [], start: date(2023, 6, 1), end: date(2023, 6, 3), latitude: 0, longitude: 0, spreadKm: 1)
        let t2 = Trip(id: "2", ids: [], start: date(2024, 8, 1), end: date(2024, 8, 3), latitude: 0, longitude: 0, spreadKm: 1)
        let t3 = Trip(id: "3", ids: [], start: date(2024, 9, 1), end: date(2024, 9, 3), latitude: 0, longitude: 0, spreadKm: 1)
        let titles = PlaceNamer.disambiguate(["1": "טיול · יוון", "2": "טיול · יוון", "3": "טיול · רומא"], trips: [t1, t2, t3])
        XCTAssertEqual(titles["1"], "טיול · יוון 2023")
        XCTAssertEqual(titles["2"], "טיול · יוון 2024")
        XCTAssertEqual(titles["3"], "טיול · רומא")
    }
}

final class AlbumAssignerTests: XCTestCase {
    private func analysis(onDevice: AlbumKind = .other, claude: AlbumKind? = nil, junk: Bool = false,
                          sharpness: Double = 1.2) -> AssetAnalysis {
        var a = AssetAnalysis()
        a.onDevice = onDevice
        a.sharpness = sharpness
        a.contrast = 40
        if let claude { a.claude = ClaudeLabel(category: claude, junk: junk, caption: "") }
        return a
    }

    private func key(_ a: AssetAnalysis?, screenshot: Bool = false, video: Bool = false,
                     loser: Bool = false, trip: String? = nil) -> AlbumKey {
        AlbumAssigner.key(isScreenshot: screenshot, isVideo: video, analysis: a, isDuplicateLoser: loser, tripID: trip)
    }

    func testDeletionComesFirst() {
        XCTAssertEqual(key(analysis(claude: .clients), screenshot: true, loser: true), AlbumKey(.duplicates))
        XCTAssertEqual(key(analysis(claude: .family, junk: true), trip: "t"), AlbumKey(.junk))
        XCTAssertEqual(key(analysis(onDevice: .nature, sharpness: 0.3), trip: "t"), AlbumKey(.duplicates))
    }

    func testBlurIsIgnoredForScreenshotsVideosAndDocuments() {
        XCTAssertEqual(key(analysis(sharpness: 0.2), screenshot: true), AlbumKey(.screenshots))
        XCTAssertEqual(key(analysis(onDevice: .pets, sharpness: 0.2), video: true), AlbumKey(.pets))
        XCTAssertEqual(key(analysis(onDevice: .documents, sharpness: 0.2)), AlbumKey(.documents))
    }

    func testClaudeSpecificCategoriesBeatScreenshotsAndTrips() {
        XCTAssertEqual(key(analysis(claude: .clients), screenshot: true), AlbumKey(.clients))
        XCTAssertEqual(key(analysis(claude: .documents), trip: "t"), AlbumKey(.documents))
        XCTAssertEqual(key(analysis(claude: .other), screenshot: true), AlbumKey(.screenshots))
    }

    func testTripsBeatGeneralCategories() {
        XCTAssertEqual(key(analysis(onDevice: .food, claude: .food), trip: "t1"), AlbumKey(.trip, tripID: "t1"))
        XCTAssertEqual(key(analysis(onDevice: .documents), trip: "t1"), AlbumKey(.documents))
    }

    func testFallsBackToClaudeThenOnDevice() {
        XCTAssertEqual(key(analysis(onDevice: .nature, claude: .kids)), AlbumKey(.kids))
        XCTAssertEqual(key(analysis(onDevice: .nature, claude: .other)), AlbumKey(.nature))
        XCTAssertEqual(key(analysis(onDevice: .other)), AlbumKey(.other))
        XCTAssertEqual(key(nil, screenshot: true), AlbumKey(.screenshots))
        XCTAssertEqual(key(nil, trip: "t"), AlbumKey(.trip, tripID: "t"))
    }

    func testAlbumKeyIgnoresTripForOtherKinds() {
        XCTAssertEqual(AlbumKey(.food, tripID: "t"), AlbumKey(.food))
        XCTAssertEqual(AlbumKey(.trip, tripID: "t").id, "trip:t")
    }
}

final class CategoryMapperTests: XCTestCase {
    func testRules() {
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: [], faces: 0, textRegions: 12)), .documents)
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: ["receipt"], faces: 0, textRegions: 0)), .documents)
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: [], faces: 4, textRegions: 0)), .events)
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: ["wedding"], faces: 0, textRegions: 0)), .events)
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: ["food"], faces: 1, textRegions: 0)), .family)
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: ["pizza"], faces: 0, textRegions: 0)), .food)
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: ["dog"], faces: 0, textRegions: 0)), .pets)
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: ["beach"], faces: 0, textRegions: 0)), .nature)
        XCTAssertEqual(CategoryMapper.category(for: VisionResult(labels: ["car"], faces: 0, textRegions: 2)), .other)
    }

    func testCaptions() {
        var a = AssetAnalysis()
        a.labels = ["unknown_thing", "dog"]
        XCTAssertEqual(CategoryMapper.caption(for: a), "כלב")
        a.faces = 3
        XCTAssertEqual(CategoryMapper.caption(for: a), "3 אנשים")
        a.claude = ClaudeLabel(category: .clients, junk: false, caption: "המלצה מלקוחה")
        XCTAssertEqual(CategoryMapper.caption(for: a), "המלצה מלקוחה")
    }

    /// Every category must be reachable with the labels Vision actually produces on this OS.
    func testMappedLabelsExistInVision() throws {
        guard let supported = VisionAnalyzer.supportedLabels() else {
            throw XCTSkip("Vision classification isn't available here")
        }
        let sets: [(String, Set<String>)] = [("documents", CategoryMapper.documentLabels),
                                             ("events", CategoryMapper.eventLabels),
                                             ("people", CategoryMapper.peopleLabels),
                                             ("food", CategoryMapper.foodLabels),
                                             ("pets", CategoryMapper.petLabels),
                                             ("nature", CategoryMapper.natureLabels)]
        for (name, labels) in sets {
            let known = labels.intersection(supported)
            XCTAssertFalse(known.isEmpty, "no \(name) label is known to Vision")
            let missing = labels.subtracting(supported).sorted()
            if !missing.isEmpty { print("Vision does not know \(name) labels: \(missing)") }
        }
    }
}
