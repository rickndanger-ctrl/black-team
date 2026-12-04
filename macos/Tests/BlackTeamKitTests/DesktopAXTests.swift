import XCTest
@testable import BlackTeamKit

final class DesktopAXTests: XCTestCase {
    func testFormattingAndVerification() {
        let element = AXMappedElement(id: "el_1", role: "button", title: "Send", value: "", enabled: true, frame: .zero)
        let map = DesktopAX.format(snapshotId: "abc", appName: "Mail", elements: [element])
        XCTAssertEqual(map, "App: Mail | Snapshot: abc\n[el_1] [button] \"Send\" (enabled)")
        XCTAssertTrue(DesktopAX.verification(map, expected: "SEND").hasPrefix("VERIFIED:"))
        XCTAssertTrue(DesktopAX.verification(map, expected: "missing").hasPrefix("DEVIATION:"))
    }
    func testStaleSnapshot() {
        XCTAssertTrue(DesktopAX.isCurrent("abc", current: "abc"))
        XCTAssertFalse(DesktopAX.isCurrent("old", current: "abc"))
        XCTAssertFalse(DesktopAX.isCurrent(nil, current: ""))
    }
}
