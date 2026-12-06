import Foundation

// How Black Team starts a model file well on this computer. The plan follows settings
// proven on a CPU laptop, and adds each one only when the llama-server build in use
// understands it, so a start never fails over a flag.

private let GiB = 1024 * 1024 * 1024

/// The flags a llama-server build accepts, read from its own help text.
private func hasFlag(_ help: String, _ flag: String) -> Bool {
    let pattern = "(^|[\\s,])" + NSRegularExpression.escapedPattern(for: flag) + "(?=[\\s,]|$)"
    guard let expression = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return false }
    return expression.firstMatch(in: help, range: NSRange(help.startIndex..., in: help)) != nil
}

public struct LlamaSupport: Equatable, Sendable {
    public var known = false
    public var threadsBatch = false, batch = false, cacheRam = false
    public var flashAttn = false, cacheTypes = false
    public var mmproj = false, mmprojOffload = false, jinja = false
    public var draft = false, mtp = false, specType = false
    /// "flag" for --no-webui, "value" for --webui none, "" for neither.
    public var webui = ""
    public var alias = false
    /// "--n-gpu-layers", "-ngl" or "" when the build has no GPU flag.
    public var gpuLayers = ""
    public var mtpHeads = false
    public var rpc = false, tensorSplit = false
}

public func supportOf(_ help: String = "") -> LlamaSupport {
    func has(_ flag: String) -> Bool { hasFlag(help, flag) }
    func contains(_ pattern: String) -> Bool {
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return false }
        return expression.firstMatch(in: help, range: NSRange(help.startIndex..., in: help)) != nil
    }
    // A text without --port is no help text at all (the build could not be asked), so the
    // basic flags every llama-server has known for years are kept rather than dropped.
    let known = has("--port")
    var support = LlamaSupport()
    support.known = known
    support.threadsBatch = has("--threads-batch")
    support.batch = has("--batch-size") && has("--ubatch-size")
    support.cacheRam = has("--cache-ram")
    support.flashAttn = has("--flash-attn")
    support.cacheTypes = has("--cache-type-k") && has("--cache-type-v")
    support.mmproj = has("--mmproj")
    support.mmprojOffload = has("--no-mmproj-offload")
    support.jinja = has("--jinja")
    support.draft = has("--spec-draft-model")
    support.mtp = help.contains("draft-mtp")
    support.specType = has("--spec-type")
    // Forks differ in the basics: some have no web UI switch, alias or GPU flag at all,
    // and some take speculative decoding as --spec-type mtp:... from heads inside the model.
    support.webui = !known || has("--no-webui") ? "flag" : has("--webui") ? "value" : ""
    support.alias = !known || has("--alias")
    support.gpuLayers = !known || has("--n-gpu-layers") ? "--n-gpu-layers" : has("-ngl") ? "-ngl" : ""
    support.rpc = has("--rpc"); support.tensorSplit = has("--tensor-split")
    support.mtpHeads = has("--spec-type") && contains(#"(^|\s)mtp:"#)
    return support
}

/// A context that fits: the model's training length, capped by the memory left beside the weights.
public func suggestContext(trainingContext: Int? = nil, bytes: Int = 0, totalMemory: Int = 0) -> Int {
    let headroom = totalMemory - bytes - 4 * GiB
    let cap = headroom >= 12 * GiB ? 32768 : headroom >= 6 * GiB ? 16384 : 8192
    let trained = trainingContext.map { $0 >= 512 ? $0 : cap } ?? cap
    return max(512, min(cap, trained, 131072))
}

/// A prompt batch and micro-batch size pair, as `--batch-size` and `--ubatch-size` take them.
public struct LaunchBatch: Codable, Equatable, Hashable, Sendable {
    public var batch: Int
    public var ubatch: Int
    public init(batch: Int, ubatch: Int) { self.batch = batch; self.ubatch = ubatch }
    /// A pair llama-server accepts: both positive, the micro-batch no larger than the batch.
    public var usable: Bool { batch > 0 && ubatch > 0 && ubatch <= batch }
    public var label: String { "\(batch)/\(ubatch)" }
}

/// Batch sizes measured for a model file on this computer, by file path. The tuner's stored result fills it in each time a
/// model is about to start (see `tunedLaunch`), and a test launch of the tuner sets the pair it is trying. `planLaunch` reads it
/// when it is not given a pair; with nothing here, today's defaults are used.
public final class TunedBatches: @unchecked Sendable {
    public static let shared = TunedBatches()
    private let lock = NSLock()
    private var byFile: [String: LaunchBatch] = [:]
    public init() {}
    public func batch(for file: String) -> LaunchBatch? { lock.lock(); defer { lock.unlock() }; return byFile[file] }
    public func set(_ batch: LaunchBatch?, for file: String) {
        lock.lock(); defer { lock.unlock() }
        if let batch, batch.usable, !file.isEmpty { byFile[file] = batch } else { byFile[file] = nil }
    }
}

public struct LaunchPlan: Equatable, Sendable {
    public var args: [String]
    public var features: [String]
    public var support: LlamaSupport
    public var refusal: String? = nil
}

/// The llama-server command line for a model. `appleSilicon` is passed in (not detected) to keep
/// this pure: the Metal build then puts every layer on the GPU unless the model sets a count.
/// `modelArchitecture` comes from the GGUF header when this is a clustered launch.
/// `batch` is a tuned batch pair; nil reads `TunedBatches.shared` for the model file, and with nothing there today's defaults apply.
public func planLaunch(model: ModelConfig, port: Int, keyFile: String, cores: Int = 4, help: String = "",
                       appleSilicon: Bool = false, cluster: ClusterLaunchPlan? = nil, modelArchitecture: String? = nil,
                       batch: LaunchBatch? = nil) -> LaunchPlan {
    let support = supportOf(help)
    let tunedBatch = (batch ?? TunedBatches.shared.batch(for: model.file)).flatMap { $0.usable ? $0 : nil }
    let qwen4Cluster = modelArchitecture == "qwen4exp" && cluster?.rpcTargets.isEmpty == false
    if qwen4Cluster {
        let required = ["--port", "--api-key-file", "--alias", "--rpc", "--tensor-split", "--split-mode",
                        "--load-mode", "--lazy-mode", "--batch-size", "--ubatch-size", "--flash-attn",
                        "--cache-type-k", "--cache-type-v", "--cache-ram", "--ctx-checkpoints", "--no-warmup", "--jinja"]
        var missing = required.filter { !hasFlag(help, $0) }
        if appleSilicon {
            if !hasFlag(help, "--device") { missing.append("--device") }
            if support.gpuLayers.isEmpty { missing.append("--n-gpu-layers") }
        }
        if !missing.isEmpty {
            let flags = missing.joined(separator: ", ")
            return LaunchPlan(args: [], features: [], support: support,
                              refusal: "The selected llama-server cannot safely start the Qwen4 cluster. Choose the Qwen4-compatible b12977 build. Unavailable options: \(flags).")
        }
    }
    let gpuLayers = model.gpuLayers > 0 ? model.gpuLayers : (appleSilicon && !support.gpuLayers.isEmpty ? 999 : 0)
    let cpuOnly = gpuLayers == 0
    let threads = model.threads > 0 ? model.threads : max(1, cores)
    var args = ["--host", "127.0.0.1", "--port", String(port), "--model", model.file, "--ctx-size", String(model.context)]
    // A build without a GPU flag is a CPU build; it is only asked for layers it can place.
    if !support.gpuLayers.isEmpty && (gpuLayers > 0 || support.gpuLayers == "--n-gpu-layers") { args += [support.gpuLayers, String(gpuLayers)] }
    args += ["--threads", String(threads), "--parallel", "1"]
    if support.alias { args += ["--alias", "black-team-local"] }
    args += ["--api-key-file", keyFile]
    if support.webui == "flag" { args.append("--no-webui") } else if support.webui == "value" { args += ["--webui", "none"] }
    var features = ["\(threads) threads"]
    if support.threadsBatch { args += ["--threads-batch", String(threads)] }
    if qwen4Cluster {
        // The known Qwen4 build can page embeddings from disk and avoid large prompt-cache allocations.
        let sizes = tunedBatch ?? LaunchBatch(batch: 128, ubatch: 64)
        args += ["--load-mode", "mmap", "--lazy-mode", "on", "--batch-size", String(sizes.batch), "--ubatch-size", String(sizes.ubatch),
                 "--cache-ram", "0", "--ctx-checkpoints", "0", "--no-warmup"]
        if hasFlag(help, "--reasoning-effort") { args += ["--reasoning-effort", "low"] }
    } else {
        // Smaller batches keep prompt processing memory down on a CPU; a GPU wants the defaults.
        // A measured pair replaces that, for any model, wherever the build takes the flags.
        if support.batch, let tunedBatch {
            args += ["--batch-size", String(tunedBatch.batch), "--ubatch-size", String(tunedBatch.ubatch)]
        } else if cpuOnly && support.batch { args += ["--batch-size", "256", "--ubatch-size", "128"] }
        // The prompt cache otherwise claims 8 GiB of RAM beside the model.
        if support.cacheRam { args += ["--cache-ram", "1024"] }
    }
    // Eight-bit KV cache halves context memory; it needs flash attention, which the CPU path provides.
    if support.flashAttn && support.cacheTypes { args += ["--flash-attn", "on", "--cache-type-k", "q8_0", "--cache-type-v", "q8_0"]; features.append("q8 cache") }
    if support.jinja { args.append("--jinja") }
    if !model.mmproj.isEmpty && support.mmproj {
        args += ["--mmproj", model.mmproj]
        if cpuOnly && support.mmprojOffload { args.append("--no-mmproj-offload") }
        features.append("vision")
    }
    if !model.draft.isEmpty && support.specType {
        let name = (model.draft as NSString).lastPathComponent
        let mtp = name.range(of: #"(^|[-_.])mtp([-_.]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil
        if support.draft && (!mtp || support.mtp) {
            args += ["--spec-type", mtp ? "draft-mtp" : "draft-simple", "--spec-draft-model", model.draft]
            features.append(mtp ? "MTP draft" : "draft model")
        } else if mtp && support.mtpHeads {
            // An MTP file beside the model says the model carries MTP heads; a build that reads them itself needs no file.
            args += ["--spec-type", "mtp:n_max=2,p_min=0.0"]
            features.append("MTP")
        }
    }
    if let cluster, !cluster.rpcTargets.isEmpty, support.rpc {
        args += ["--rpc", cluster.rpcTargets.joined(separator: ",")]
        if qwen4Cluster {
            args += ["--split-mode", "layer"]
            if appleSilicon {
                // Each Black Team guest exposes one Metal device; the planner puts its weights before this Mac's.
                let devices = cluster.rpcTargets.indices.map { "RPC\($0)" } + ["MTL0"]
                args += ["--device", devices.joined(separator: ",")]
            }
        }
        if support.tensorSplit { args += ["--tensor-split", cluster.tensorSplit.map(String.init).joined(separator: ",")] }
        let count = cluster.rpcTargets.count
        features.append("cluster (\(count) peer\(count == 1 ? "" : "s"))")
    }
    return LaunchPlan(args: args, features: features, support: support)
}
