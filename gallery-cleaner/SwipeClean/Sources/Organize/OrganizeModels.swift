import SwiftUI

/// The kinds of albums smart organize can build. Raw values are stored in the cache and
/// double as the category names Claude answers with, so don't rename them.
enum AlbumKind: String, Codable, CaseIterable, Identifiable {
    case duplicates
    case junk
    case screenshots
    case documents
    case trip
    case family
    case kids
    case selfies
    case events
    case food
    case pets
    case nature
    case work
    case clients
    case memes
    case shopping
    case other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .duplicates: return "כפילויות וטשטוש"
        case .junk: return "תמונות מיותרות"
        case .screenshots: return "צילומי מסך"
        case .documents: return "קבלות ומסמכים"
        case .trip: return "טיולים"
        case .family: return "אנשים ומשפחה"
        case .kids: return "ילדים"
        case .selfies: return "סלפי"
        case .events: return "אירועים וחברים"
        case .food: return "אוכל"
        case .pets: return "חיות"
        case .nature: return "נוף וטבע"
        case .work: return "עבודה ותוכן"
        case .clients: return "המלצות ושיחות עם לקוחות"
        case .memes: return "ממים ובדיחות"
        case .shopping: return "קניות ומוצרים"
        case .other: return "כל השאר"
        }
    }

    var icon: String {
        switch self {
        case .duplicates: return "square.on.square"
        case .junk: return "trash"
        case .screenshots: return "iphone"
        case .documents: return "doc.text.fill"
        case .trip: return "airplane"
        case .family: return "person.2.fill"
        case .kids: return "face.smiling"
        case .selfies: return "person.crop.square"
        case .events: return "party.popper.fill"
        case .food: return "fork.knife"
        case .pets: return "pawprint.fill"
        case .nature: return "leaf.fill"
        case .work: return "briefcase.fill"
        case .clients: return "bubble.left.and.bubble.right.fill"
        case .memes: return "theatermasks.fill"
        case .shopping: return "bag.fill"
        case .other: return "photo.on.rectangle"
        }
    }

    var color: Color {
        switch self {
        case .duplicates: return Theme.delete
        case .junk: return Color(red: 1.0, green: 0.45, blue: 0.35)
        case .trip: return Color(red: 0.45, green: 0.85, blue: 1.0)
        case .documents, .work, .clients: return Color(red: 0.55, green: 0.65, blue: 1.0)
        case .family, .kids, .selfies, .events: return Color(red: 0.95, green: 0.70, blue: 1.0)
        case .food, .shopping: return Color(red: 1.0, green: 0.80, blue: 0.45)
        case .pets, .nature: return Color(red: 0.50, green: 0.95, blue: 0.70)
        case .screenshots, .memes, .other: return Color(red: 0.70, green: 0.78, blue: 1.0)
        }
    }

    /// Albums whose photos are suggested for deletion instead of being saved as an album.
    var isDeletion: Bool { self == .duplicates || self == .junk }

    /// Specific categories Claude can tell apart better than on-device vision; they win over
    /// screenshots and trips (a client's message is a screenshot, but it belongs with the clients).
    var isSpecific: Bool {
        switch self {
        case .documents, .work, .clients, .memes, .shopping: return true
        default: return false
        }
    }

    /// The categories Claude may answer with (everything except what's decided on the device).
    static let claudeCategories: [AlbumKind] = [.documents, .work, .clients, .memes, .shopping,
                                                .family, .kids, .selfies, .events, .food, .pets, .nature, .other]
}

/// Identifies one album: a kind, plus the trip for trip albums.
struct AlbumKey: Hashable, Codable, Identifiable {
    let kind: AlbumKind
    let tripID: String?

    init(_ kind: AlbumKind, tripID: String? = nil) {
        self.kind = kind
        self.tripID = kind == .trip ? tripID : nil
    }

    var id: String { tripID.map { "trip:\($0)" } ?? kind.rawValue }
}

/// What Claude said about one photo.
struct ClaudeLabel: Codable, Equatable {
    var category: AlbumKind
    var junk: Bool
    var caption: String
}

/// Everything learned about one photo. Cached between runs so a second run is fast (and free with Claude).
struct AssetAnalysis: Codable, Equatable {
    /// Bump when the on-device algorithm changes, so old cache entries are recomputed.
    static let currentVersion = 1

    var version = AssetAnalysis.currentVersion
    var fingerprint: ImageFingerprint?
    /// Edge strength relative to contrast (see `ImageMetrics.sharpness`). Higher is sharper.
    var sharpness: Double = 1
    var contrast: Double = 0
    var labels: [String] = []
    var faces = 0
    var textRegions = 0
    var onDevice: AlbumKind = .other
    var size: Int64 = 0
    var claude: ClaudeLabel?

    var isBlurry: Bool { ImageMetrics.isBlurry(sharpness: sharpness, contrast: contrast) }
}

/// Cheap per-photo facts that come straight from PhotoKit (no image loading).
struct AssetMeta {
    let id: String
    let isVideo: Bool
    let isScreenshot: Bool
    let isFavorite: Bool
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: Double
    let date: Date?
    let latitude: Double?
    let longitude: Double?

    var pixels: Int { pixelWidth * pixelHeight }
}

/// Decides which album a photo goes to. Pure, so it's unit-tested.
enum AlbumAssigner {
    static func key(isScreenshot: Bool,
                    isVideo: Bool,
                    analysis: AssetAnalysis?,
                    isDuplicateLoser: Bool,
                    tripID: String?) -> AlbumKey {
        if isDuplicateLoser { return AlbumKey(.duplicates) }
        guard let analysis else {
            if isScreenshot { return AlbumKey(.screenshots) }
            if let tripID { return AlbumKey(.trip, tripID: tripID) }
            return AlbumKey(.other)
        }
        let claude = analysis.claude
        if claude?.junk == true { return AlbumKey(.junk) }

        let isDocument = analysis.onDevice == .documents || claude?.category == .documents
        if !isScreenshot && !isVideo && !isDocument && !(claude?.category.isSpecific ?? false) && analysis.isBlurry {
            return AlbumKey(.duplicates)
        }
        if let c = claude?.category, c.isSpecific { return AlbumKey(c) }
        if isScreenshot { return AlbumKey(.screenshots) }
        if analysis.onDevice == .documents { return AlbumKey(.documents) }
        if let tripID { return AlbumKey(.trip, tripID: tripID) }
        if let c = claude?.category, c != .other { return AlbumKey(c) }
        return AlbumKey(analysis.onDevice)
    }
}

/// A mutable reference for results produced inside PhotoKit callbacks.
final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
