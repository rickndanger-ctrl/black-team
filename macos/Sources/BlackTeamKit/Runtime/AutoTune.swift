import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Tuning a model by itself. The first time a model file Black Team starts itself has loaded on this computer (and again when the
// llama.cpp program, the model file or the computer changes), Black Team runs the same short optimization the "Optimize" button
// runs, shows it as a notice with a Skip, and keeps the result like a manual one. Until then the model starts with the usual safe
// launch defaults (Core/Launch.swift `planLaunch`), which this file never changes.
//
// It runs once per (computer, llama.cpp program, model file): the stored result's fingerprint (Runtime/Tune.swift) says whether a
// model is tuned and current. A Skip, or a run that failed, is remembered here with the same fingerprint, so it does not start
// again until one of those changes. It never starts while a response or a harness request is being written on the model.

// MARK: What is remembered

/// A model auto-tuning should leave alone for now: the person skipped it, or it failed. `fingerprint` is what the model was then.
public struct AutoTuneRecord: Codable, Equatable, Sendable {
    public var key: String
    /// "skipped" or "failed".
    public var outcome: String
    public var fingerprint: TuneFingerprint
    public var date: String
    public var reason: String?
    public init(key: String, outcome: String, fingerprint: TuneFingerprint, date: String, reason: String? = nil) {
        self.key = key; self.outcome = outcome; self.fingerprint = fingerprint; self.date = date; self.reason = reason
    }
}

/// `autotune.json` in the data folder: the on/off setting (on unless turned off) and one record per model key. Private (0600), written atomically.
public final class AutoTuneStore: @unchecked Sendable {
    public let stateDir: String
    private let filename: String
    private let lock = NSLock()
    private static let limit = 64

    private struct Document: Codable { var version: Int; var enabled: Bool?; var models: [String: AutoTuneRecord] }

    public init(stateDir: String) {
        self.stateDir = stateDir
        filename = stateDir + "/autotune.json"
    }

    // A missing or damaged file means on, with nothing remembered.
    private func load() -> Document {
        let info = CoreFS.stat(filename)
        guard info.error == 0, (info.mode & S_IFMT) == S_IFREG, info.size <= 256 * 1024,
              let data = FileManager.default.contents(atPath: filename),
              let document = try? JSONDecoder().decode(Document.self, from: data), document.version == 1 else {
            return Document(version: 1, enabled: nil, models: [:])
        }
        return document
    }

    private func write(_ document: Document) throws {
        try privateDirectory(stateDir)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let data = try encoder.encode(document) + Data("\n".utf8)
        try CoreFS.writeAtomic(filename, data, temporary: "\(stateDir)/.autotune-\(CoreFS.hex(12)).tmp")
    }

    /// On unless the person turned it off.
    public var enabled: Bool { lock.lock(); defer { lock.unlock() }; return load().enabled ?? true }

    public func setEnabled(_ on: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        var document = load()
        document.enabled = on
        try write(document)
    }

    public func record(_ key: String) -> AutoTuneRecord? { lock.lock(); defer { lock.unlock() }; return load().models[key] }

    public func save(_ record: AutoTuneRecord) throws {
        lock.lock(); defer { lock.unlock() }
        var document = load()
        document.models[record.key] = record
        if document.models.count > Self.limit {
            for key in document.models.sorted(by: { $0.value.date < $1.value.date }).prefix(document.models.count - Self.limit).map(\.key) where key != record.key {
                document.models[key] = nil
            }
        }
        try write(document)
    }

    public func remove(_ key: String) throws {
        lock.lock(); defer { lock.unlock() }
        var document = load()
        if document.models.removeValue(forKey: key) != nil { try write(document) }
    }
}

// MARK: Deciding

/// What auto-tuning makes of a model now.
public enum AutoTuneDecision: String, Equatable, Sendable {
    /// Not tuned on this computer yet, or its result is out of date: tune it.
    case tune
    /// A current tuned result exists.
    case current
    /// The person changed the settings by hand after a result: theirs are used, and Black Team leaves them alone.
    case handEdited
    /// The person skipped it for this llama.cpp program and model file.
    case skipped
    /// It failed for this llama.cpp program and model file.
    case failed
    /// Not a model file Black Team starts itself (a server or a cloud model).
    case notAModelFile
    /// The person turned auto-tuning off.
    case off
}

/// Whether a failed automatic run says something lasting about the model. A cause outside the model (no free port, a time limit, a
/// cluster that was slow or had a guest leave) is not remembered, so the next try runs again.
public func autoTuneFailureIsLasting(_ reason: String?) -> Bool {
    guard let text = reason?.lowercased(), !text.isEmpty else { return true }
    let passing = ["local model port", "deadlineexceeded", "timed out", "time limit", "from instant cluster", "busy", "previous model process"]
    return !passing.contains { text.contains($0) }
}

/// Whether to tune `model` now, from its stored result, what auto-tuning remembers of it and its fingerprint now. Pure.
public func autoTuneDecision(model: ModelConfig, entry: TuneEntry?, record: AutoTuneRecord?, now: TuneFingerprint, enabled: Bool = true) -> AutoTuneDecision {
    guard enabled else { return .off }
    guard model.source == "gguf" else { return .notAModelFile }
    if let entry, entry.kind == "tuned", let stored = entry.fingerprint {
        if entry.handEdited == true { return .handEdited }
        if tuneStaleReasons(stored, now: now).isEmpty { return .current }
    }
    if let record, tuneStaleReasons(record.fingerprint, now: now).isEmpty {
        if record.outcome == "failed" { return autoTuneFailureIsLasting(record.reason) ? .failed : .tune }
        return .skipped
    }
    return .tune
}

/// How a run that Black Team or the person started ended, as auto-tuning needs to know it.
enum OptimizeOutcome: Equatable, Sendable {
    case done
    case stopped
    case failed(String)
}

// MARK: Watching

/// The watch loop and how long the model has been quiet. Held by the Backend; idle until `startAutoTune()`.
final class AutoTuneController: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var quietSince: Double?
    private var holdOffUntil: Double = 0

    /// After a run that failed for a passing cause: no new automatic run before `until` (uptime seconds), so a cause that stays does not
    /// stop and start the model over and over.
    func holdOff(until: Double) { lock.lock(); holdOffUntil = until; lock.unlock() }
    func isHeldOff(now: Double) -> Bool { lock.lock(); defer { lock.unlock() }; return now < holdOffUntil }

    func begin(_ make: () -> Task<Void, Never>) {
        lock.lock(); defer { lock.unlock() }
        if task == nil { task = make() }
    }
    func end() { lock.lock(); let held = task; task = nil; quietSince = nil; lock.unlock(); held?.cancel() }

    /// Seconds the model has been loaded with nothing running on it, as of `now`; `quiet` false starts the count again.
    func quiet(_ quiet: Bool, now: Double) -> Double {
        lock.lock(); defer { lock.unlock() }
        guard quiet else { quietSince = nil; return 0 }
        if quietSince == nil { quietSince = now }
        return now - quietSince!
    }
}

/// What one look found. `.started` means an optimization is now running.
public enum AutoTuneCheck: Equatable, Sendable {
    case started
    /// Nothing to do: why, in a short stable word ("off", "current", "skipped", "failed", "not a model file", "not in your list").
    case nothing(String)
    /// Not now, try again later: "not loaded", "busy", "optimizing", "closing", "another program runs the model".
    case later(String)
}

extension Backend {
    /// The on/off setting and the remembered skips (`autotune.json` in the data folder).
    public var autoTuneStore: AutoTuneStore { AutoTuneStore(stateDir: dataFolder) }

    /// Whether Black Team tunes a model by itself the first time it loads. On unless turned off.
    public var autoTuneEnabled: Bool { autoTuneStore.enabled }
    public func setAutoTune(enabled: Bool) throws { try autoTuneStore.setEnabled(enabled); changed() }

    /// Starts watching for a model that has loaded and is not tuned on this computer yet. Called by the app and the Linux desktop service
    /// (not by the Backend itself, so tests and the command line never tune by surprise). Every `interval` seconds it looks; a model that has
    /// been loaded with nothing running on it for `settle` seconds is tuned. Ends at `shutdown()`.
    public func startAutoTune(interval: Double = 5, settle: Double = 20) {
        repairShrunkenTuning()
        autoTune.begin {
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    guard let self, !Task.isCancelled, !self.locked({ self.closing }) else { return }
                    let quiet = await self.modelIsQuiet()
                    if self.autoTune.quiet(quiet, now: ProcessInfo.processInfo.systemUptime) >= settle,
                       !self.autoTune.isHeldOff(now: ProcessInfo.processInfo.systemUptime) {
                        if case .started = await self.autoTuneCheck() { _ = self.autoTune.quiet(false, now: 0) }
                    }
                }
            }
        }
    }

    /// Stops watching. A run already going is not stopped (Skip does that).
    public func stopAutoTune() { autoTune.end() }

    /// The model is loaded and nothing is being written on it.
    private func modelIsQuiet() async -> Bool {
        if isBusy || tuneState.running { return false }
        let state = await runtime.status()
        guard state.state == .ready, !state.busy else { return false }
        return await !modelRequestsInFlight(state)
    }

    /// One look: starts the short optimization when the model in use is loaded, idle, and not tuned for this computer, llama.cpp program
    /// and model file yet (nor skipped or failed for them). Never waits for the work. The watch loop calls it; tests call it directly.
    @discardableResult
    public func autoTuneCheck() async -> AutoTuneCheck {
        if locked({ closing }) { return .later("closing") }
        let store = autoTuneStore
        guard store.enabled else { return .nothing(AutoTuneDecision.off.rawValue) }
        if tuneState.running { return .later("optimizing") }
        if isBusy { return .later("busy") }
        guard let config = try? configStore.read() else { return .later("not loaded") }
        guard config.model.source == "gguf" else { return .nothing("not a model file") }
        let key = keyOf(config.model)
        guard let model = savedModels.find(key) else { return .nothing("not in your list") }
        if engineLock.refusalForLocalModel() != nil { return .later("another program runs the model") }

        let decision = autoTuneDecision(model: model, entry: tuning.entry(key), record: store.record(key),
                                        now: tuneFingerprint(model: model, hardware: tuneEnvironment.hardware()), enabled: true)
        guard decision == .tune else {
            switch decision {
            case .handEdited: return .nothing("edited")
            case .notAModelFile: return .nothing("not a model file")
            default: return .nothing(decision.rawValue)
            }
        }
        // Only a model that has loaded, with no response and no harness request running on it.
        let state = await runtime.status()
        guard state.state == .ready else { return .later("not loaded") }
        if state.busy || isBusy { return .later("busy") }
        if await modelRequestsInFlight(state) { return .later("busy") }

        do {
            switch try await optimize(key: key, auto: true) {
            case .started: return .started
            case .skipped(let reason): return .later(reason)
            }
        } catch {
            // The model cannot be started as it is set up: remembered, so it is not tried again until something changes.
            if autoTuneFailureIsLasting(messageOf(error)) { remember(model, outcome: "failed", reason: messageOf(error)) }
            else { autoTune.holdOff(until: ProcessInfo.processInfo.systemUptime + 600) }
            return .nothing(AutoTuneDecision.failed.rawValue)
        }
    }

    /// Called when any optimization of a model file ends. A Skip (the window's Skip, or Stop on a manual run) is remembered so the model
    /// is not tuned by itself again until the llama.cpp program, the model file or the computer changes; so is a failed automatic run.
    /// A finished run needs nothing here: its stored result says the model is tuned. Closing the app is not a Skip.
    func autoTuneFinished(_ model: ModelConfig, auto: Bool, outcome: OptimizeOutcome) {
        guard model.source == "gguf" else { return }
        switch outcome {
        case .done: try? autoTuneStore.remove(keyOf(model))
        case .stopped: if !locked({ closing }) { remember(model, outcome: "skipped", reason: nil) }
        case .failed(let why):
            guard auto else { return }
            if autoTuneFailureIsLasting(why) { remember(model, outcome: "failed", reason: why) }
            else { autoTune.holdOff(until: ProcessInfo.processInfo.systemUptime + 600) }
        }
    }

    private func remember(_ model: ModelConfig, outcome: String, reason: String?) {
        let record = AutoTuneRecord(key: keyOf(model), outcome: outcome, fingerprint: tuneFingerprint(model: model, hardware: tuneEnvironment.hardware()),
                                    date: EText.iso(now()), reason: reason)
        try? autoTuneStore.save(record)
    }

    /// Whether llama-server says one of its slots is working on a request: a harness talks to the model directly, so Black Team only
    /// learns of its requests this way. A server that does not answer (an older build, `--no-slots`) counts as idle.
    func modelRequestsInFlight(_ state: RuntimeStatus) async -> Bool {
        guard let port = state.port, let url = URL(string: "http://127.0.0.1:\(port)/slots") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        for (name, value) in (try? await runtime.requestHeaders()) ?? [:] { request.setValue(value, forHTTPHeaderField: name) }
        let sent = request, fetch = self.fetch
        guard let (data, http) = try? await withDeadline(ms: 3000, { try await fetch(sent) }), (200..<300).contains(http.statusCode),
              let slots = (try? JSONValue.parse(data))?.array else { return false }
        return slots.contains { $0["is_processing"]?.bool == true }
    }
}
