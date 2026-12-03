import XCTest
@testable import BlackTeamKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class LocalBoundaryTests: XCTestCase {
    func testCloudRulesCannotBeOverridden() throws {
        let rules = CloudRules { _ in CloudEndpoint(base: "https://example.com", host: "example.com") }
        XCTAssertThrowsError(try rules("https://example.com")) { XCTAssertEqual(($0 as? BlackTeamError)?.message, localOnlyNotice) }
        XCTAssertThrowsError(try cloudEndpoint("https://example.com"))
    }

    func testLegacyCloudSelectionLoadsAsLocal() throws {
        let dir = makeTemporaryFolder(self)
        let store = try ConfigStore(stateDir: dir, defaultWorkspace: dir)
        let json = """
        {"model":{"source":"cloud","endpoint":"https://example.com/v1","apiKey":"old","id":"remote"},"workspace":"\(dir)","cloudProfiles":[{}]}
        """
        try Data(json.utf8).write(to: URL(fileURLWithPath: store.filename))
        let config = try store.read()
        XCTAssertEqual(config.model.source, "gguf")
        XCTAssertEqual(config.model.apiKey, "")
        XCTAssertEqual(config.workspace, dir)
        XCTAssertThrowsError(try store.save(["model": ["source": "cloud"]]))
    }

    func testLegacyCloudSettingsDoNotReplaceLocalModels() throws {
        let dir = makeTemporaryFolder(self)
        let store = try ConfigStore(stateDir: dir, defaultWorkspace: dir)
        for source in ["server", "gguf"] {
            let json: JSONValue = ["model": ["source": .string(source), "name": "Kept", "id": "local", "context": 32768], "workspace": .string(dir), "cloudProfiles": []]
            let bytes = Data(json.text().utf8)
            try bytes.write(to: URL(fileURLWithPath: store.filename))
            let config = try store.read()
            XCTAssertEqual(config.model.source, source)
            XCTAssertEqual(config.model.name, "Kept")
            XCTAssertEqual(config.model.context, 32768)
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: store.filename)), bytes)
        }
    }

    func testInlineToolCallsAndTruncation() throws {
        let result = Engine.inlineToolCalls("Before <tool_call>{\"name\":\"read\",\"arguments\":{\"path\":\"a\"}}</tool_call> after")
        XCTAssertEqual(result.calls.first?.name, "read")
        XCTAssertEqual(try JSONValue.parse(result.calls[0].arguments)["path"]?.string, "a")
        XCTAssertEqual(result.text, "Before  after")
        let output = Engine.boundedToolOutput(String(repeating: "a", count: 5000) + String(repeating: "z", count: 5000))
        XCTAssertLessThanOrEqual(output.count, 6000)
        XCTAssertTrue(output.hasPrefix("aaa")); XCTAssertTrue(output.hasSuffix("zzz"))
        XCTAssertTrue(output.contains("[truncated "))
    }

    func testRetryTransientStatusAndNotClientError() async throws {
        let attempts = Counter()
        let request = URLRequest(url: URL(string: "http://127.0.0.1:1/v1")!)
        let fetch: HTTPStreamFetch = { _ in (httpResponse(attempts.next() < 2 ? 503 : 200), lines([])) }
        let result = try await localStreamWithRetry(request, fetch: fetch, delay: { _ in })
        XCTAssertEqual(result.0.statusCode, 200)
        let client: HTTPStreamFetch = { _ in (httpResponse(400), lines([])) }
        let refused = try await localStreamWithRetry(request, fetch: client, delay: { _ in XCTFail("4xx must not retry") })
        XCTAssertEqual(refused.0.statusCode, 400)
    }
}
