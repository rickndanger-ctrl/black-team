import XCTest
@testable import BlackTeamKit

final class GuestRPCSelectionTests: XCTestCase {
    func testAbsoluteExecutableOverrideIsSelected() throws {
        let path = "/bin/sh"
        let selected = try ClusterCoordinator.locateRPCServerExecutable(environment: ["BLACK_TEAM_CLUSTER_RPC_EXECUTABLE": path])
        XCTAssertEqual(selected, path)
        XCTAssertEqual(GuestRPCProcess.arguments(port: 50062), ["-H", "127.0.0.1", "-p", "50062"])
    }

    func testInvalidOverrideDoesNotFallBackToAnOlderWorker() {
        for path in ["ggml-rpc-server", "/dev/null", "/bin/sh\0another"] {
            XCTAssertThrowsError(try ClusterCoordinator.locateRPCServerExecutable(environment: ["BLACK_TEAM_CLUSTER_RPC_EXECUTABLE": path]))
        }
    }
}
