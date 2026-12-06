#if os(macOS)
import XCTest
@testable import BlackTeamKit

final class NativeHermesTests: XCTestCase {
    func testCompleteResourcesExposeOptInWithoutChangingTheEngineOrToolChoices() async throws {
        let fixture = try BackendFixture(self)
        let backend = try fixture.make()
        let files = FileManager.default
        let resources = URL(fileURLWithPath: fixture.files.dir).appendingPathComponent("Resources", isDirectory: true)
        let scripts = resources.appendingPathComponent("scripts", isDirectory: true)
        let companion = resources.appendingPathComponent("plugins/companion-tools", isDirectory: true)
        let source = URL(fileURLWithPath: backend.home).appendingPathComponent(".hermes/hermes-agent", isDirectory: true)
        let binaries = source.appendingPathComponent("venv/bin", isDirectory: true)
        for directory in [scripts, companion, binaries] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for file in [scripts.appendingPathComponent("agent-runner.py"), companion.appendingPathComponent("__init__.py"),
                     source.appendingPathComponent("hermes_bootstrap.py"), source.appendingPathComponent("cli.py")] {
            try Data().write(to: file)
        }
        let python = binaries.appendingPathComponent("python")
        try files.createSymbolicLink(at: python, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))

        var previous = try backend.integrations.read()
        previous.hermes.coding = false
        previous.hermes.browser = true
        try backend.integrations.save(previous)
        backend.configureNativeHermes(resources: resources)
        XCTAssertFalse(backend.nativeHermesAvailable)

        try Data().write(to: companion.appendingPathComponent("plugin.yaml"))
        backend.configureNativeHermes(resources: resources)
        XCTAssertTrue(backend.nativeHermesAvailable)
        XCTAssertEqual(try backend.integrations.read(), previous)

        try await backend.enableInstalledHermesForNative()
        var expected = previous
        expected.hermes.enabled = true
        expected.hermes.source = source.path
        expected.hermes.python = python.path
        XCTAssertEqual(try backend.integrations.read(), expected)
    }
}
#endif
