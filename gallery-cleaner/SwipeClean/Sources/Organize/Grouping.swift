import CoreLocation
import Foundation

// MARK: - Duplicates

struct DuplicateCandidate {
    let id: String
    let fingerprint: ImageFingerprint
    let isVideo: Bool
    let isScreenshot: Bool
    let duration: Double
    let isFavorite: Bool
    let sharpness: Double
    let contrast: Double
    let pixels: Int
    let size: Int64
}

/// Groups near-identical photos as they arrive. Each group keeps its best photo;
/// the others ("losers") are suggested for deletion.
final class DuplicateIndex {
    private var candidates: [String: DuplicateCandidate] = [:]
    private var cells: [[Int]: [String]] = [:]
    private var groupOf: [String: Int] = [:]
    private var members: [Int: [String]] = [:]
    private var keeper: [Int: String] = [:]
    private var nextGroup = 0

    /// Near-black / near-flat frames have meaningless fingerprints; never group them.
    static let minContrast = 6.0

    static func canMatch(_ a: DuplicateCandidate, _ b: DuplicateCandidate) -> Bool {
        guard a.isVideo == b.isVideo, a.isScreenshot == b.isScreenshot else { return false }
        if a.isVideo && abs(a.duration - b.duration) > 1.0 { return false }
        if a.isScreenshot {
            // Screenshots of the same app look alike; only exact copies count.
            return a.pixels == b.pixels
                && a.fingerprint.bitDistance(to: b.fingerprint) <= 2
                && a.fingerprint.colorDistance(to: b.fingerprint) <= 2
        }
        return a.fingerprint.isDuplicate(of: b.fingerprint)
    }

    /// True if `a` should be kept over `b`.
    static func isBetter(_ a: DuplicateCandidate, than b: DuplicateCandidate) -> Bool {
        if a.isFavorite != b.isFavorite { return a.isFavorite }
        let pa = Double(a.pixels)
        let pb = Double(b.pixels)
        if pa > pb * 1.1 { return true }
        if pb > pa * 1.1 { return false }
        if abs(a.sharpness - b.sharpness) > 0.05 { return a.sharpness > b.sharpness }
        if a.size != b.size { return a.size > b.size }
        return a.id < b.id
    }

    func isLoser(_ id: String) -> Bool {
        guard let g = groupOf[id], let list = members[g], list.count > 1 else { return false }
        return keeper[g] != id
    }

    var losers: Set<String> {
        var result = Set<String>()
        for (g, list) in members where list.count > 1 {
            for id in list where id != keeper[g] { result.insert(id) }
        }
        return result
    }

    /// Groups with at least two photos, keeper first.
    var groups: [[String]] {
        members.compactMap { g, list -> [String]? in
            guard list.count > 1, let k = keeper[g] else { return nil }
            return [k] + list.filter { $0 != k }.sorted()
        }
        .sorted { $0[0] < $1[0] }
    }

    /// Adds a photo and returns the ids whose loser status changed (possibly including the new one).
    @discardableResult
    func insert(_ c: DuplicateCandidate) -> Set<String> {
        guard candidates[c.id] == nil, c.contrast >= Self.minContrast else { return [] }
        candidates[c.id] = c

        let cell = c.fingerprint.colorCell
        var matchedGroups = Set<Int>()
        for dr in -1...1 {
            for dg in -1...1 {
                for db in -1...1 {
                    let key = [cell[0] + dr, cell[1] + dg, cell[2] + db]
                    for other in cells[key] ?? [] {
                        guard let o = candidates[other], let g = groupOf[other] else { continue }
                        if !matchedGroups.contains(g) && Self.canMatch(c, o) { matchedGroups.insert(g) }
                    }
                }
            }
        }
        cells[cell, default: []].append(c.id)

        guard !matchedGroups.isEmpty else {
            let g = nextGroup
            nextGroup += 1
            groupOf[c.id] = g
            members[g] = [c.id]
            keeper[g] = c.id
            return []
        }

        var all: [String] = []
        for g in matchedGroups { all.append(contentsOf: members[g] ?? []) }
        let before = Set(all.filter { isLoser($0) })

        let target = matchedGroups.min()!
        for g in matchedGroups where g != target {
            members[g] = nil
            keeper[g] = nil
        }
        all.append(c.id)
        for id in all { groupOf[id] = target }
        members[target] = all
        var best = c
        for id in all {
            if let other = candidates[id], Self.isBetter(other, than: best) { best = other }
        }
        keeper[target] = best.id

        let after = Set(all.filter { isLoser($0) })
        return before.symmetricDifference(after)
    }
}

// MARK: - Trips

struct GeoPoint {
    let id: String
    let latitude: Double
    let longitude: Double
    let date: Date
}

struct Trip: Equatable {
    let id: String
    let ids: [String]
    let start: Date
    let end: Date
    let latitude: Double
    let longitude: Double
    /// Farthest photo from the center, in km. Small spread → name it after the city.
    let spreadKm: Double
}

enum TripClusterer {
    /// About 25 km cells for finding "home".
    static let cellDegrees = 0.25
    static let minDistanceKm = 100.0
    static let maxGapDays = 3.0
    /// A bigger jump between consecutive photos starts a new trip (e.g. Greece → New York).
    static let maxHopKm = 800.0
    static let minPhotos = 3
    static let minPointsForHome = 5

    static func distanceKm(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = 6371.0
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * atan2(a.squareRoot(), (1 - a).squareRoot())
    }

    /// The center of the most photographed ~25 km area.
    static func home(_ points: [GeoPoint]) -> (latitude: Double, longitude: Double)? {
        guard points.count >= minPointsForHome else { return nil }
        var cells: [String: [GeoPoint]] = [:]
        for p in points {
            let key = "\(Int(floor(p.latitude / cellDegrees)))_\(Int(floor(p.longitude / cellDegrees)))"
            cells[key, default: []].append(p)
        }
        guard let best = cells.max(by: { a, b in
            a.value.count != b.value.count ? a.value.count < b.value.count : a.key > b.key
        })?.value else { return nil }
        let lat = best.map(\.latitude).reduce(0, +) / Double(best.count)
        let lon = best.map(\.longitude).reduce(0, +) / Double(best.count)
        return (lat, lon)
    }

    static func trips(_ points: [GeoPoint]) -> [Trip] {
        guard let home = home(points) else { return [] }
        let far = points
            .filter { distanceKm(home.latitude, home.longitude, $0.latitude, $0.longitude) > minDistanceKm }
            .sorted { $0.date < $1.date }

        var segments: [[GeoPoint]] = []
        var current: [GeoPoint] = []
        for p in far {
            if let last = current.last {
                let gapDays = p.date.timeIntervalSince(last.date) / 86_400
                let hop = distanceKm(last.latitude, last.longitude, p.latitude, p.longitude)
                if gapDays > maxGapDays || hop > maxHopKm {
                    segments.append(current)
                    current = []
                }
            }
            current.append(p)
        }
        if !current.isEmpty { segments.append(current) }

        return segments.filter { $0.count >= minPhotos }.map { seg -> Trip in
            let lat = seg.map(\.latitude).reduce(0, +) / Double(seg.count)
            let lon = seg.map(\.longitude).reduce(0, +) / Double(seg.count)
            let spread = seg.map { distanceKm(lat, lon, $0.latitude, $0.longitude) }.max() ?? 0
            let start = seg.first!.date
            return Trip(id: "trip-\(Int(start.timeIntervalSince1970))", ids: seg.map(\.id),
                        start: start, end: seg.last!.date, latitude: lat, longitude: lon, spreadKm: spread)
        }
    }
}

// MARK: - Trip names

enum PlaceNamer {
    private static let monthFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "he_IL")
        f.dateFormat = "LLLL yyyy"
        return f
    }()

    static func title(place: String) -> String { "טיול · \(place)" }

    /// Used until (or if) the place name arrives: "טיול · יוני 2024".
    static func fallbackTitle(for trip: Trip) -> String {
        title(place: monthFormatter.string(from: trip.start))
    }

    /// Rounded location used as a cache key, so the same area isn't looked up twice.
    static func cacheKey(for trip: Trip) -> String {
        String(format: "%.1f,%.1f,%d", trip.latitude, trip.longitude, trip.spreadKm < 60 ? 0 : 1)
    }

    /// City for a compact trip, country for a spread-out one. Needs network; nil on failure.
    static func lookUpPlace(for trip: Trip) async -> String? {
        let location = CLLocation(latitude: trip.latitude, longitude: trip.longitude)
        guard let placemark = try? await CLGeocoder()
            .reverseGeocodeLocation(location, preferredLocale: Locale(identifier: "he_IL")).first else { return nil }
        if trip.spreadKm < 60 {
            return placemark.locality ?? placemark.administrativeArea ?? placemark.country
        }
        return placemark.country ?? placemark.administrativeArea
    }

    /// Two trips to the same place get their year appended ("טיול · יוון 2023", "טיול · יוון 2024").
    static func disambiguate(_ titles: [String: String], trips: [Trip]) -> [String: String] {
        var counts: [String: Int] = [:]
        for title in titles.values { counts[title, default: 0] += 1 }
        var result = titles
        let years = DateFormatter()
        years.dateFormat = "yyyy"
        for trip in trips {
            guard let title = titles[trip.id], (counts[title] ?? 0) > 1 else { continue }
            result[trip.id] = "\(title) \(years.string(from: trip.start))"
        }
        return result
    }
}
