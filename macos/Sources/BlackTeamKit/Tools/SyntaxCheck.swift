import Foundation

public enum SyntaxCheck {
    /// Checks syntax only. Unsupported formats and unavailable optional compilers are skipped.
    public static func check(path: String) -> String? {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext == "json" {
            do { _ = try JSONValue.parse(Data(contentsOf: URL(fileURLWithPath: path))); return nil }
            catch { return String("Invalid JSON: \(error.localizedDescription)".prefix(600)) }
        }
        let executable: String
        let arguments: [String]
        switch ext {
        case "py": executable = "/usr/bin/python3"; arguments = ["-m", "py_compile", path]
        case "sh", "bash": executable = "/bin/bash"; arguments = ["-n", path]
        case "js", "mjs", "cjs":
            guard let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
            executable = node; arguments = ["--check", path]
        case "swift": executable = "/usr/bin/swiftc"; arguments = ["-parse", path]
        default: return nil
        }
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("blackteam-syntax-" + UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let output = folder.appendingPathComponent("output")
            FileManager.default.createFile(atPath: output.path, contents: nil)
            let handle = try FileHandle(forWritingTo: output)
            defer { try? handle.close() }
            let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
            process.standardOutput = handle; process.standardError = handle
            var environment = ProcessInfo.processInfo.environment
            environment["PYTHONPYCACHEPREFIX"] = folder.appendingPathComponent("cache").path
            process.environment = environment
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            try process.run()
            if done.wait(timeout: .now() + 3) == .timedOut {
                process.terminate()
                return "Syntax check timed out after 3 seconds."
            }
            guard process.terminationStatus != 0 else { return nil }
            let data = (try? Data(contentsOf: output)) ?? Data()
            let diagnostic = String(decoding: data.suffix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return String((diagnostic.isEmpty ? "Syntax check failed." : diagnostic).suffix(600))
        } catch { return String("Syntax check could not run: \(error.localizedDescription)".prefix(600)) }
    }
}
