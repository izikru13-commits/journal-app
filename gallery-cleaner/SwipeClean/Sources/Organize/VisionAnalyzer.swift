import CoreGraphics
import Vision

/// What Apple's on-device Vision framework sees in a photo.
struct VisionResult: Equatable {
    var labels: [String] = []
    var faces = 0
    var textRegions = 0
}

enum VisionAnalyzer {
    /// Labels below this confidence are ignored.
    static let minConfidence: Float = 0.3

    static func analyze(_ image: CGImage, isVideo: Bool) -> VisionResult {
        var result = VisionResult()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])

        let classify = VNClassifyImageRequest()
        prepare(classify)
        if (try? handler.perform([classify])) != nil {
            let observations = classify.results ?? []
            result.labels = observations
                .filter { $0.confidence >= minConfidence }
                .sorted { $0.confidence > $1.confidence }
                .prefix(10)
                .map(\.identifier)
        }

        let faces = VNDetectFaceRectanglesRequest()
        prepare(faces)
        if (try? handler.perform([faces])) != nil {
            result.faces = faces.results?.count ?? 0
        }

        if !isVideo {
            let text = VNDetectTextRectanglesRequest()
            prepare(text)
            if (try? handler.perform([text])) != nil {
                result.textRegions = text.results?.count ?? 0
            }
        }
        return result
    }

    private static func prepare(_ request: VNRequest) {
        // A hint to Vision to keep its resource use down (we scan thousands of photos in the background).
        request.preferBackgroundProcessing = true
        #if targetEnvironment(simulator)
        // The simulator has no Neural Engine / GPU path for some Vision models.
        request.usesCPUOnly = true
        #endif
    }

    /// Every label Vision can produce on this OS (used by tests to validate the mapping).
    static func supportedLabels() -> Set<String>? {
        let request = VNClassifyImageRequest()
        prepare(request)
        guard let ids = try? request.supportedIdentifiers() else { return nil }
        return Set(ids)
    }
}

/// Maps Vision's labels, faces and text to one of the on-device album kinds.
enum CategoryMapper {
    static let documentLabels: Set<String> = ["document", "receipt", "paper", "text", "handwriting", "menu",
                                              "letter", "newspaper", "book", "blackboard", "whiteboard", "map",
                                              "screenshot"]
    static let eventLabels: Set<String> = ["party", "celebration", "wedding", "concert", "crowd", "stage",
                                           "performance", "birthday_cake", "fireworks", "festival", "dancing",
                                           "graduation", "nightclub", "conference", "balloon", "christmas_tree",
                                           "sport", "stadium", "parade"]
    static let peopleLabels: Set<String> = ["people", "adult", "child", "baby", "toddler", "portrait", "selfie",
                                            "teen", "girl", "boy", "woman", "man", "family", "kid"]
    static let foodLabels: Set<String> = ["food", "meal", "dessert", "cake", "pizza", "burger", "sushi", "pasta",
                                          "salad", "bread", "fruit", "vegetable", "breakfast", "coffee", "beverage",
                                          "drink", "wine", "cocktail", "ice_cream", "cookie", "chocolate",
                                          "sandwich", "soup", "steak", "seafood", "noodles", "baked_goods",
                                          "dining_room", "restaurant", "barbecue", "pastry", "cheese", "egg"]
    static let petLabels: Set<String> = ["animal", "dog", "cat", "pet", "bird", "horse", "puppy", "kitten",
                                         "fish", "rabbit", "hamster", "parrot", "cattle", "sheep", "goat",
                                         "butterfly", "insect", "reptile", "turtle", "duck"]
    static let natureLabels: Set<String> = ["landscape", "mountain", "beach", "ocean", "sea", "sky",
                                            "sunset_sunrise", "forest", "lake", "river", "waterfall", "desert",
                                            "snow", "flower", "garden", "park", "shore", "sand", "cloudy",
                                            "night_sky", "hill", "canyon", "field", "jungle", "tree", "plant",
                                            "grass", "rainbow", "cliff", "island", "volcano"]

    /// Text-heavy images (many detected text lines) count as documents.
    static let documentTextRegions = 8

    static func category(for result: VisionResult) -> AlbumKind {
        let labels = Set(result.labels)
        if !labels.isDisjoint(with: documentLabels) || result.textRegions >= documentTextRegions {
            return .documents
        }
        if result.faces >= 3 || !labels.isDisjoint(with: eventLabels) { return .events }
        if result.faces >= 1 || !labels.isDisjoint(with: peopleLabels) { return .family }
        if !labels.isDisjoint(with: foodLabels) { return .food }
        if !labels.isDisjoint(with: petLabels) { return .pets }
        if !labels.isDisjoint(with: natureLabels) { return .nature }
        return .other
    }

    static let hebrew: [String: String] = [
        "dog": "כלב", "cat": "חתול", "bird": "ציפור", "horse": "סוס", "animal": "חיה", "pet": "חיית מחמד",
        "beach": "חוף", "mountain": "הר", "sunset_sunrise": "שקיעה", "sky": "שמיים", "ocean": "ים", "sea": "ים",
        "forest": "יער", "lake": "אגם", "river": "נהר", "waterfall": "מפל", "desert": "מדבר", "snow": "שלג",
        "flower": "פרח", "garden": "גינה", "tree": "עץ", "landscape": "נוף", "night_sky": "שמי לילה",
        "food": "אוכל", "meal": "ארוחה", "pizza": "פיצה", "cake": "עוגה", "coffee": "קפה", "dessert": "קינוח",
        "burger": "המבורגר", "sushi": "סושי", "salad": "סלט", "bread": "לחם", "wine": "יין", "drink": "משקה",
        "party": "מסיבה", "wedding": "חתונה", "concert": "הופעה", "celebration": "חגיגה", "crowd": "קהל",
        "birthday_cake": "עוגת יום הולדת", "fireworks": "זיקוקים",
        "baby": "תינוק", "child": "ילד", "people": "אנשים", "adult": "אנשים", "portrait": "דיוקן",
        "document": "מסמך", "receipt": "קבלה", "text": "טקסט", "menu": "תפריט", "book": "ספר",
        "car": "רכב", "city": "עיר", "cityscape": "נוף עירוני", "building": "בניין", "street": "רחוב"
    ]

    /// A short Hebrew description for the live caption ("כלב", "3 אנשים", "מסמך").
    static func caption(for analysis: AssetAnalysis) -> String {
        if let claude = analysis.claude, !claude.caption.isEmpty { return claude.caption }
        if analysis.faces >= 2 { return "\(analysis.faces) אנשים" }
        if analysis.faces == 1 { return "אדם אחד" }
        for label in analysis.labels {
            if let word = hebrew[label] { return word }
        }
        if analysis.textRegions >= documentTextRegions { return "טקסט" }
        return "תמונה"
    }
}
