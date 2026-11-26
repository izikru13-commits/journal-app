import CoreGraphics
import Foundation
import Security

enum ClaudeModel: String, CaseIterable, Identifiable, Codable {
    case opus = "claude-opus-5-5"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .opus: return "Opus 5.5 · הכי מדויק"
        case .haiku: return "Haiku 5.5 · הכי זול"
        }
    }

    /// USD per million tokens (first-party API list prices).
    var inputPrice: Double { self == .opus ? 4.0 : 0.10 }
    var outputPrice: Double { self == .opus ? 20.0 : 0.50 }
}

enum ClaudeError: Error, Equatable {
    case badKey
    case rateLimited
    case server(Int)
    case badRequest(String)
    case refusal
    case invalidResponse
    case network
}

/// Sorts photo thumbnails into albums with Claude (Messages API over plain HTTPS — there's no Swift SDK).
/// Only small JPEG thumbnails are sent, 16 per request, and the answer is constrained to a JSON schema.
struct ClaudeClassifier {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let batchSize = 16
    static let thumbnailSide: CGFloat = 384

    let apiKey: String
    let model: ClaudeModel
    var session: URLSession = .shared
    var maxRetries = 2
    /// Base delay for retries when the server doesn't send retry-after (tests shorten it).
    var retryDelay: Double = 2

    static let systemPrompt = """
    You sort photos from a personal phone gallery into albums. For each numbered photo, return:
    - category, one of:
      documents: receipts, invoices, bills, forms, IDs, tickets, printed or handwritten pages, whiteboards, slides.
      work: work and content creation — app or computer screenshots, code, dashboards, presentations, social posts, product or marketing material, office or desk setups.
      clients: screenshots of conversations or reviews where a customer gives feedback, thanks or a recommendation, and business chats with customers.
      memes: memes, jokes, viral images, stickers, funny screenshots.
      shopping: products, online stores, prices, items someone considered buying.
      family: people in everyday or family moments (not big events).
      kids: babies or children as the main subject.
      selfies: selfies.
      events: parties, weddings, concerts, celebrations, groups of friends going out.
      food: food and drinks.
      pets: pets and other animals.
      nature: landscapes, sea, sky, plants, scenery.
      other: anything else.
    - junk: true only for photos with no lasting value — accidental or pocket shots, nearly black or blank frames, \
    extremely blurry shots, one-time codes or other temporary information. When unsure, false.
    - caption: 1–4 words in Hebrew describing the photo (e.g. "קבלה מהסופר", "כלב בפארק").
    """

    static var schema: [String: Any] {
        let categories: [String: Any] = ["type": "string", "enum": AlbumKind.claudeCategories.map(\.rawValue)]
        let properties: [String: Any] = [
            "index": ["type": "integer"],
            "category": categories,
            "junk": ["type": "boolean"],
            "caption": ["type": "string"]
        ]
        let item: [String: Any] = [
            "type": "object",
            "properties": properties,
            "required": ["index", "category", "junk", "caption"],
            "additionalProperties": false
        ]
        let results: [String: Any] = ["type": "array", "items": item]
        return [
            "type": "object",
            "properties": ["results": results],
            "required": ["results"],
            "additionalProperties": false
        ]
    }

    /// JSON body for one batch of JPEG thumbnails.
    static func requestBody(model: ClaudeModel, images: [Data]) -> [String: Any] {
        var content: [[String: Any]] = []
        for (i, jpeg) in images.enumerated() {
            content.append(["type": "text", "text": "Photo \(i):"])
            content.append([
                "type": "image",
                "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]
            ])
        }
        content.append(["type": "text", "text": "Classify all \(images.count) photos above (indexes 0–\(images.count - 1))."])

        let format: [String: Any] = ["type": "json_schema", "schema": schema]
        let outputConfig: [String: Any] = ["effort": "low", "format": format]
        let message: [String: Any] = ["role": "user", "content": content]
        var body: [String: Any] = [
            "model": model.rawValue,
            "max_tokens": 8000,
            "system": systemPrompt,
            "output_config": outputConfig,
            "messages": [message]
        ]
        if model == .opus {
            // If a safety classifier declines, the API retries on a suitable fallback model in the same call.
            body["fallbacks"] = "default"
        }
        return body
    }

    func makeRequest(images: [Data]) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if model == .opus {
            request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: Self.requestBody(model: model, images: images))
        return request
    }

    /// Reads the labels out of a Messages API response. Keys are photo indexes in the batch.
    static func parse(_ data: Data, count: Int) throws -> [Int: ClaudeLabel] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeError.invalidResponse
        }
        if root["stop_reason"] as? String == "refusal" { throw ClaudeError.refusal }
        let blocks = root["content"] as? [[String: Any]] ?? []
        guard let text = blocks.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
              let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            throw ClaudeError.invalidResponse
        }
        var labels: [Int: ClaudeLabel] = [:]
        for item in results {
            guard let index = item["index"] as? Int, index >= 0, index < count,
                  let raw = item["category"] as? String,
                  let category = AlbumKind(rawValue: raw),
                  AlbumKind.claudeCategories.contains(category) else { continue }
            let caption = (item["caption"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            labels[index] = ClaudeLabel(category: category, junk: item["junk"] as? Bool ?? false,
                                        caption: String(caption.prefix(30)))
        }
        guard !labels.isEmpty else { throw ClaudeError.invalidResponse }
        return labels
    }

    /// Classifies one batch, retrying rate limits and server errors.
    func classify(images: [Data]) async throws -> [Int: ClaudeLabel] {
        let request = try makeRequest(images: images)
        var attempt = 0
        while true {
            let data: Data
            let response: URLResponse
            do {
                let pair = try await session.data(for: request)
                data = pair.0
                response = pair.1
            } catch {
                if attempt < maxRetries {
                    attempt += 1
                    try await sleep(seconds: retryDelay * Double(attempt))
                    continue
                }
                throw ClaudeError.network
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200:
                return try Self.parse(data, count: images.count)
            case 401, 403:
                throw ClaudeError.badKey
            case 429, 500...599:
                guard attempt < maxRetries else {
                    throw status == 429 ? ClaudeError.rateLimited : ClaudeError.server(status)
                }
                attempt += 1
                let header = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")
                let wait = header.flatMap { Double($0) } ?? retryDelay * Double(attempt)
                try await sleep(seconds: min(wait, 30))
            default:
                let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                    .flatMap { $0["error"] as? [String: Any] }?["message"] as? String
                throw ClaudeError.badRequest(message ?? "HTTP \(status)")
            }
        }
    }

    private func sleep(seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }

    /// Rough cost in USD: ~200 input tokens per 384 px thumbnail (image + its share of the prompt)
    /// and ~60 output tokens (answer + brief thinking at low effort).
    static func estimatedCost(photos: Int, model: ClaudeModel) -> Double {
        let input = Double(photos) * 200
        let output = Double(photos) * 60
        return (input * model.inputPrice + output * model.outputPrice) / 1_000_000
    }

    static func formatCost(_ dollars: Double) -> String {
        if dollars < 0.01 { return "פחות מסנט" }
        return String(format: "$%.2f", dollars)
    }
}

/// The Anthropic API key lives in the Keychain, never in the progress files.
enum KeychainStore {
    private static let service = "com.swipeclean.app.anthropic"
    private static let account = "api-key"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static var apiKey: String? {
        get {
            var q = query
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
                  let data = item as? Data,
                  let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
            return key
        }
        set {
            SecItemDelete(query as CFDictionary)
            guard let newValue, !newValue.isEmpty else { return }
            var q = query
            q[kSecValueData as String] = Data(newValue.utf8)
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }
}
