import XCTest
@testable import BlackTeamKit

/// Covers `BrowserBridge` routing and the `browser`/`computer` tool definitions on `Tools`.
final class ComputerUseTests: XCTestCase {
    private var savedHandler: (@Sendable (BrowserCommand) async throws -> String)?

    override func setUp() { savedHandler = BrowserBridge.shared.handler }
    override func tearDown() { BrowserBridge.shared.handler = savedHandler }

    func testMissingHandlerFallbackMessage() async throws {
        BrowserBridge.shared.handler = nil
        let result = try await BrowserBridge.shared.run(BrowserCommand(action: "open", url: "https://example.com"))
        XCTAssertTrue(result.contains("Browser tab") || result.contains("harness"))
        XCTAssertTrue(result.contains("headless") || result.contains("open"))
    }

    func testHandlerReceivesCommandAndReturnsResult() async throws {
        var seen: BrowserCommand?
        BrowserBridge.shared.handler = { command in
            seen = command
            return "ok: \(command.action)"
        }
        let result = try await BrowserBridge.shared.run(BrowserCommand(action: "open", url: "https://example.com"))
        XCTAssertEqual(result, "ok: open")
        XCTAssertEqual(seen?.url, "https://example.com")
    }

    func testHandlerRoutesReadClickTypeEval() async throws {
        var actions: [String] = []
        BrowserBridge.shared.handler = { command in
            actions.append(command.action)
            switch command.action {
            case "read": return "title/url/text"
            case "click": return "clicked \(command.selector ?? command.text ?? "")"
            case "type": return "typed \(command.text ?? "") into \(command.selector ?? "")"
            case "eval": return "eval:\(command.script ?? "")"
            default: return "?"
            }
        }
        let read = try await BrowserBridge.shared.run(BrowserCommand(action: "read"))
        let click = try await BrowserBridge.shared.run(BrowserCommand(action: "click", selector: "#go"))
        let type = try await BrowserBridge.shared.run(BrowserCommand(action: "type", selector: "#q", text: "hello"))
        let eval = try await BrowserBridge.shared.run(BrowserCommand(action: "eval", script: "1+1"))
        XCTAssertEqual(actions, ["read", "click", "type", "eval"])
        XCTAssertEqual(read, "title/url/text")
        XCTAssertEqual(click, "clicked #go")
        XCTAssertEqual(type, "typed hello into #q")
        XCTAssertEqual(eval, "eval:1+1")
    }

    func testToolsExposesBrowserAndComputerSchemas() throws {
        let names = Tools.DESKTOP_SCHEMAS.compactMap { $0["function"]?["name"]?.string }
        XCTAssertEqual(names, ["browser", "computer"])
        let browser = try XCTUnwrap(Tools.DESKTOP_SCHEMAS.first { $0["function"]?["name"]?.string == "browser" })
        let browserActions = browser["function"]?["parameters"]?["properties"]?["action"]?["enum"]?.array?.compactMap(\.string) ?? []
        XCTAssertEqual(Set(browserActions), Set(["open", "read", "click", "type", "eval", "open_many", "tabs", "close", "search", "snapshot", "click_ref", "fill_ref"]))
        let computer = try XCTUnwrap(Tools.DESKTOP_SCHEMAS.first { $0["function"]?["name"]?.string == "computer" })
        let computerActions = computer["function"]?["parameters"]?["properties"]?["action"]?["enum"]?.array?.compactMap(\.string) ?? []
        XCTAssertTrue(computerActions.contains("list_windows"))
        XCTAssertTrue(computerActions.contains("click"))
    }

    func testBrowserToolDispatchFlowsThroughBridge() async throws {
        BrowserBridge.shared.handler = { command in "dispatched:\(command.action):\(command.url ?? "")" }
        let tools = try Tools(workspace: NSTemporaryDirectory(), artifacts: NSTemporaryDirectory(), undoDir: NSTemporaryDirectory())
        let result = await tools.callDesktop("browser", ["action": "open", "url": "https://example.com"])
        XCTAssertEqual(result.output, "dispatched:open:https://example.com")
        XCTAssertFalse(result.error)
    }

    func testUnknownDesktopToolName() async throws {
        let tools = try Tools(workspace: NSTemporaryDirectory(), artifacts: NSTemporaryDirectory(), undoDir: NSTemporaryDirectory())
        let result = await tools.callDesktop("nope", [:])
        XCTAssertTrue(result.error)
        XCTAssertTrue(result.output.contains("Unknown tool"))
    }

    func testComputerSafeActionsRunWithoutApproval() async throws {
        // list_windows/open_app/screenshot must not call `ask`, since they are auto-allowed.
        var asked = false
        let tools = try Tools(workspace: NSTemporaryDirectory(), artifacts: NSTemporaryDirectory(), undoDir: NSTemporaryDirectory(),
                               ask: { _ in asked = true; return "deny" })
        _ = await tools.callDesktop("computer", ["action": "list_windows"])
        XCTAssertFalse(asked)
    }

    func testComputerRiskyActionAsksAndHonorsDecline() async throws {
        var askedCommand = ""
        let tools = try Tools(workspace: NSTemporaryDirectory(), artifacts: NSTemporaryDirectory(), undoDir: NSTemporaryDirectory(),
                               ask: { request in askedCommand = request.command; return "deny" })
        let result = await tools.callDesktop("computer", ["action": "click", "x": 10, "y": 10])
        XCTAssertEqual(askedCommand, "computer click")
        XCTAssertTrue(result.error)
        XCTAssertTrue(result.output.contains("declined"))
    }
}
