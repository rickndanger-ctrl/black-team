import Foundation

// Replays a captured task somewhere disposable, so a candidate never touches the person's own files,
// then checks whether the result passes with a plain, deterministic command.

/// A disposable copy of the current workspace. Verification commands still run with user permissions.
public final class IsolatedWorkspace {
    public let path: String
    private var cleanedUp = false
    private let protectedSnapshot: [String: Data]

    private init(path: String, protectedSnapshot: [String: Data]) {
        self.path = path; self.protectedSnapshot = protectedSnapshot
    }

    /// Copies files without retaining links to the original repository or external paths.
    public static func make(for task: CapturedTask) throws -> IsolatedWorkspace {
        if let base = task.baseCommit, OrgGit.head(task.workspacePath) != base {
            throw BlackTeamError("The captured workspace has moved to a different commit.")
        }
        let root = NSTemporaryDirectory() + "blackteam-rematch-" + UUID().uuidString
        try privateDirectory(root)
        do {
            let source = URL(fileURLWithPath: task.workspacePath, isDirectory: true)
            guard let entries = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isSymbolicLinkKey], options: []) else {
                throw BlackTeamError("Could not inspect the workspace.")
            }
            for case let url as URL in entries {
                if url.lastPathComponent == ".git" {
                    guard url.deletingLastPathComponent().standardizedFileURL == source.standardizedFileURL else {
                        throw BlackTeamError("Replay does not support nested Git repositories.")
                    }
                    entries.skipDescendants(); continue
                }
                if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                    throw BlackTeamError("Replay does not support workspaces containing symbolic links.")
                }
            }
            let dest = root + "/work"
            try FileManager.default.copyItem(atPath: task.workspacePath, toPath: dest)
            let git = dest + "/.git"
            if FileManager.default.fileExists(atPath: git) { try FileManager.default.removeItem(atPath: git) }
            let snapshot = try protectedFiles(at: dest)
            return IsolatedWorkspace(path: dest, protectedSnapshot: snapshot)
        } catch {
            try? FileManager.default.removeItem(atPath: root)
            throw error
        }
    }

    private static func protectedFiles(at path: String) throws -> [String: Data] {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            throw BlackTeamError("Could not inspect protected files.")
        }
        var files: [String: Data] = [:]
        for case let url as URL in entries {
            let relative = String(url.path.dropFirst(root.path.count + 1))
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true { throw BlackTeamError("Replay contains a symbolic link.") }
            if values.isRegularFile == true && relative.range(of: #"(^|/)Tests/|Tests\.swift$|_test\.[A-Za-z0-9]+$"#, options: .regularExpression) != nil {
                files[relative] = try Data(contentsOf: url)
            }
        }
        return files
    }

    fileprivate func protectedFilesUntouched() -> Bool {
        guard let current = try? Self.protectedFiles(at: path) else { return false }
        return current == protectedSnapshot
    }

    public func cleanup() {
        guard !cleanedUp else { return }
        cleanedUp = true
        try? FileManager.default.removeItem(atPath: (path as NSString).deletingLastPathComponent)
    }

    deinit { cleanup() }
}

/// What a verification run found.
public struct VerifyResult: Equatable, Sendable {
    public var exitCode: Int32
    public var passed: Bool
    public var outputTail: String
    public var durationSec: Double
    /// True when no protected test file (under `Tests/`, `*Tests.swift`, `*_test.*`) was changed by the candidate.
    public var protectedFilesUntouched: Bool

    public init(exitCode: Int32, passed: Bool, outputTail: String, durationSec: Double, protectedFilesUntouched: Bool) {
        self.exitCode = exitCode; self.passed = passed; self.outputTail = outputTail; self.durationSec = durationSec
        self.protectedFilesUntouched = protectedFilesUntouched
    }
}

/// Runs a task's `verifyCommand` inside an isolated workspace and reports exit code, trimmed output, timing,
/// and whether any protected test file was tampered with.
public struct DeterministicVerifier: Sendable {
    public var timeout: TimeInterval

    public init(timeout: TimeInterval = 60) { self.timeout = timeout }

    /// Runs `task.verifyCommand` via `/bin/zsh -lc` (`/bin/bash -lc` where zsh is not installed) inside `workspace`.
    public func run(_ task: CapturedTask, in workspace: IsolatedWorkspace) -> VerifyResult {
        guard !task.verifyCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return VerifyResult(exitCode: -1, passed: false, outputTail: "A verify command is required.", durationSec: 0, protectedFilesUntouched: workspace.protectedFilesUntouched())
        }
        let started = Date()
        let process = Process(), pipe = Pipe()
        // zsh where it is installed (every Mac); most Linux computers have none, so bash there, as the engine's other tools use.
        process.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: "/bin/zsh") ? "/bin/zsh" : "/bin/bash")
        process.arguments = ["-lc", task.verifyCommand]
        process.currentDirectoryURL = URL(fileURLWithPath: workspace.path)
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        var exitCode: Int32 = -1
        var output = ""
        do {
            try process.run()
            let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            killer.cancel()
            exitCode = process.terminationStatus
            output = String(decoding: data, as: UTF8.self)
        } catch {
            output = "Could not start the verify command."
        }
        let duration = Date().timeIntervalSince(started)
        let tail = redactSecrets(String(JS.trim(output).suffix(1500)))
        let protectedUntouched = workspace.protectedFilesUntouched()
        return VerifyResult(exitCode: exitCode, passed: exitCode == 0, outputTail: tail, durationSec: duration, protectedFilesUntouched: protectedUntouched)
    }
}
