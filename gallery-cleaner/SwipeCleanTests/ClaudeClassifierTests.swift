import XCTest
@testable import SwipeClean

/// Serves canned HTTP responses so the Claude client is tested without network or a real key.
final class StubURLProtocol: URLProtocol {
    static var responses: [(status: Int, body: Data, headers: [String: String])] = []
    static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let next = Self.responses.isEmpty ? (status: 500, body: Data(), headers: [:]) : Self.responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: next.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: next.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class ClaudeClassifierTests: XCTestCase {
    private let jpegs = [Data([0xFF, 0xD8, 0x01]), Data([0xFF, 0xD8, 0x02])]

    override func setUp() {
        super.setUp()
        StubURLProtocol.responses = []
        StubURLProtocol.requests = []
    }

    private func classifier(_ model: ClaudeModel = .opus) -> ClaudeClassifier {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return ClaudeClassifier(apiKey: "sk-ant-test", model: model, session: URLSession(configuration: config),
                                maxRetries: 2, retryDelay: 0.01)
    }

    private func messageJSON(results: String, stopReason: String = "end_turn") -> Data {
        let body: [String: Any] = [
            "id": "msg_test",
            "type": "message",
            "role": "assistant",
            "stop_reason": stopReason,
            "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": results]]
        ]
        return try! JSONSerialization.data(withJSONObject: body)
    }

    func testRequestBodyAndHeaders() throws {
        let request = try classifier(.opus).makeRequest(images: jpegs)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, ClaudeClassifier.endpoint)
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "sk-ant-test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-beta"), ClaudeClassifier.fallbackBeta)

        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        let config = try XCTUnwrap(body["output_config"] as? [String: Any])
        XCTAssertEqual(config["effort"] as? String, "low")
        let format = try XCTUnwrap(config["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertNil(body["thinking"], "thinking can't be disabled on these models; it's left to effort")

        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let content = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, jpegs.count * 2 + 1)
        let image = try XCTUnwrap(content[1]["source"] as? [String: Any])
        XCTAssertEqual(image["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(image["data"] as? String, jpegs[0].base64EncodedString())
    }

    func testHaikuHasNoFallback() throws {
        let request = try classifier(.haiku).makeRequest(images: jpegs)
        XCTAssertNil(request.value(forHTTPHeaderField: "anthropic-beta"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5")
        XCTAssertNil(body["fallbacks"])
    }

    func testSchemaListsEveryClaudeCategory() throws {
        let schema = ClaudeClassifier.schema
        let results = try XCTUnwrap((schema["properties"] as? [String: Any])?["results"] as? [String: Any])
        let item = try XCTUnwrap(results["items"] as? [String: Any])
        let category = try XCTUnwrap((item["properties"] as? [String: Any])?["category"] as? [String: Any])
        XCTAssertEqual(category["enum"] as? [String], AlbumKind.claudeCategories.map(\.rawValue))
        XCTAssertEqual(item["additionalProperties"] as? Bool, false)
    }

    func testParseResults() throws {
        let json = """
        {"results":[{"index":0,"category":"clients","junk":false,"caption":"המלצה מלקוח"},
                    {"index":1,"category":"food","junk":true,"caption":"צלחת"},
                    {"index":7,"category":"food","junk":false,"caption":"out of range"},
                    {"index":0,"category":"duplicates","junk":false,"caption":"not allowed"}]}
        """
        let labels = try ClaudeClassifier.parse(messageJSON(results: json), count: 2)
        XCTAssertEqual(labels[0], ClaudeLabel(category: .clients, junk: false, caption: "המלצה מלקוח"))
        XCTAssertEqual(labels[1], ClaudeLabel(category: .food, junk: true, caption: "צלחת"))
        XCTAssertEqual(labels.count, 2)
    }

    func testParseRefusalAndGarbage() {
        XCTAssertThrowsError(try ClaudeClassifier.parse(messageJSON(results: "", stopReason: "refusal"), count: 1)) {
            XCTAssertEqual($0 as? ClaudeError, .refusal)
        }
        XCTAssertThrowsError(try ClaudeClassifier.parse(messageJSON(results: "not json"), count: 1)) {
            XCTAssertEqual($0 as? ClaudeError, .invalidResponse)
        }
        XCTAssertThrowsError(try ClaudeClassifier.parse(Data("<html>".utf8), count: 1)) {
            XCTAssertEqual($0 as? ClaudeError, .invalidResponse)
        }
    }

    func testRetriesRateLimitThenSucceeds() async throws {
        let ok = messageJSON(results: #"{"results":[{"index":0,"category":"pets","junk":false,"caption":"כלב"}]}"#)
        StubURLProtocol.responses = [(429, Data(), ["retry-after": "0"]), (200, ok, [:])]
        let labels = try await classifier().classify(images: [jpegs[0]])
        XCTAssertEqual(labels[0]?.category, .pets)
        XCTAssertEqual(StubURLProtocol.requests.count, 2)
    }

    func testBadKeyStopsImmediately() async {
        StubURLProtocol.responses = [(401, Data(#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#.utf8), [:])]
        do {
            _ = try await classifier().classify(images: [jpegs[0]])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ClaudeError, .badKey)
        }
        XCTAssertEqual(StubURLProtocol.requests.count, 1)
    }

    func testBadRequestCarriesTheMessage() async {
        StubURLProtocol.responses = [(400, Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"bad image"}}"#.utf8), [:])]
        do {
            _ = try await classifier().classify(images: [jpegs[0]])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? ClaudeError, .badRequest("bad image"))
        }
    }

    func testCostEstimate() {
        XCTAssertEqual(ClaudeClassifier.estimatedCost(photos: 1000, model: .opus), 2.0, accuracy: 0.3)
        XCTAssertLessThan(ClaudeClassifier.estimatedCost(photos: 1000, model: .haiku), 0.1)
        XCTAssertEqual(ClaudeClassifier.formatCost(0.004), "פחות מסנט")
        XCTAssertEqual(ClaudeClassifier.formatCost(1.5), "$1.50")
    }
}
