import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

private let ggufLimit = 16 * 1024 * 1024
private let ggufTypes: [UInt32: String] = [0: "u8", 1: "i8", 2: "u16", 3: "i16", 4: "u32", 5: "i32", 6: "f32", 7: "bool", 8: "string", 9: "array", 10: "u64", 11: "i64", 12: "f64"]
private let ggufSizes: [String: Int] = ["u8": 1, "i8": 1, "u16": 2, "i16": 2, "u32": 4, "i32": 4, "f32": 4, "bool": 1, "u64": 8, "i64": 8, "f64": 8]
private let ggufShardName = try! NSRegularExpression(pattern: #"^(.+)-([0-9]{5})-of-([0-9]{5})(\.gguf)$"#, options: [.caseInsensitive])

public struct GGUFMetadata: Equatable, Sendable {
    public var version: Int
    public var metadata: [String: JSONValue]
}

/// Reads the header's key-value pairs. `wanted` chooses which keys are kept (all when nil).
/// Arrays keep at most 64 items.
public func readMetadata(_ file: String, wanted: ((String) -> Bool)? = nil) throws -> GGUFMetadata {
    try readGGUF(file, wanted: wanted, missingFileLabel: "ENOENT").metadata
}

/// Measures all shards of a model. The lazy span is the part of a Qwen4 GGUF
/// occupied by its per-layer embedding table, which llama.cpp can page from disk.
public func clusterGGUFSize(_ path: String) throws -> (fileBytes: Int, lazyEmbeddingBytes: Int) {
    let url = URL(fileURLWithPath: path)
    let filename = url.lastPathComponent
    var paths = [path]
    if let match = ggufShardName.firstMatch(in: filename, range: NSRange(filename.startIndex..., in: filename)) {
        let name = filename as NSString
        let index = Int(name.substring(with: match.range(at: 2))) ?? 0
        let count = Int(name.substring(with: match.range(at: 3))) ?? 0
        guard count > 0, (1...count).contains(index) else { throw BlackTeamError("Invalid GGUF shard name.") }
        let prefix = name.substring(with: match.range(at: 1))
        let suffix = name.substring(with: match.range(at: 4))
        paths = (1...count).map { number in
            let shard = prefix + String(format: "-%05d-of-%05d", number, count) + suffix
            return url.deletingLastPathComponent().appendingPathComponent(shard).path
        }
    }

    var fileBytes = 0
    var lazyEmbeddingBytes = 0
    var qwen4 = false
    for (index, shard) in paths.enumerated() {
        let info = try readGGUF(shard, wanted: { ["general.architecture", "general.alignment", "split.count", "split.no"].contains($0) },
                                sizeTensors: { metadata in
                                    qwen4 || (index == 0 && metadata["general.architecture"]?.string == "qwen4exp")
                                })
        let metadata = info.metadata.metadata
        if index == 0 { qwen4 = metadata["general.architecture"]?.string == "qwen4exp" }
        if paths.count > 1 {
            guard metadata["split.count"]?.double == Double(paths.count), metadata["split.no"]?.double == Double(index) else {
                throw BlackTeamError("Invalid split metadata in GGUF shard \(URL(fileURLWithPath: shard).lastPathComponent).")
            }
        } else if let count = metadata["split.count"]?.double, count > 1 {
            throw BlackTeamError("Select a numbered GGUF shard so its sibling files can be found.")
        }
        let (total, overflow) = fileBytes.addingReportingOverflow(info.fileBytes)
        guard !overflow else { throw BlackTeamError("The GGUF shards exceed the supported file size.") }
        fileBytes = total
        if info.lazyEmbeddingBytes > 0 {
            guard lazyEmbeddingBytes == 0 else { throw BlackTeamError("The GGUF has duplicate lazy embedding tensors.") }
            lazyEmbeddingBytes = info.lazyEmbeddingBytes
        }
    }
    return (fileBytes, lazyEmbeddingBytes)
}

private func readGGUF(_ file: String, wanted: ((String) -> Bool)?, missingFileLabel: String? = nil,
                      sizeTensors: ([String: JSONValue]) -> Bool = { _ in false }) throws
    -> (metadata: GGUFMetadata, fileBytes: Int, lazyEmbeddingBytes: Int) {
    guard let handle = FileHandle(forReadingAtPath: file) else {
        throw BlackTeamError("GGUF model cannot be read: \(missingFileLabel ?? URL(fileURLWithPath: file).lastPathComponent).")
    }
    defer { try? handle.close() }
    guard let fileBytes = Int(exactly: try handle.seekToEnd()) else { throw BlackTeamError("The GGUF exceeds the supported file size.") }
    var at = 0
    func need(_ count: Int) throws {
        if count > ggufLimit - at { throw BlackTeamError("GGUF metadata is larger than expected.") }
        if count > fileBytes - at { throw BlackTeamError("GGUF file ends inside its metadata.") }
    }
    func skip(_ count: Int) throws {
        try need(count)
        at += count
    }
    func read(_ bytes: UnsafeMutableRawBufferPointer) throws {
        try need(bytes.count)
        if bytes.isEmpty { return }
        guard pread(handle.fileDescriptor, bytes.baseAddress, bytes.count, off_t(at)) == bytes.count else {
            throw BlackTeamError("GGUF file ends inside its metadata.")
        }
        at += bytes.count
    }
    func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        var value: T = 0
        try withUnsafeMutableBytes(of: &value, read)
        return T(littleEndian: value)
    }
    func scalar(_ type: String) throws -> JSONValue {
        switch type {
        case "u8": return .number(Double(try integer(UInt8.self)))
        case "i8": return .number(Double(try integer(Int8.self)))
        case "u16": return .number(Double(try integer(UInt16.self)))
        case "i16": return .number(Double(try integer(Int16.self)))
        case "u32": return .number(Double(try integer(UInt32.self)))
        case "i32": return .number(Double(try integer(Int32.self)))
        case "f32": return .number(Double(Float(bitPattern: try integer(UInt32.self))))
        case "bool": return .bool(try integer(UInt8.self) != 0)
        case "u64": return .number(Double(try integer(UInt64.self)))
        case "i64": return .number(Double(try integer(Int64.self)))
        default: return .number(Double(bitPattern: try integer(UInt64.self)))
        }
    }
    func string(keep: Bool = true) throws -> String {
        let length = try integer(UInt64.self)
        guard length <= UInt64(ggufLimit) else { throw BlackTeamError("GGUF string is too long.") }
        if !keep {
            try skip(Int(length))
            return ""
        }
        try need(Int(length))
        var data = Data(count: Int(length))
        try data.withUnsafeMutableBytes(read)
        return String(decoding: data, as: UTF8.self)
    }
    func value(_ type: String, keep: Bool) throws -> JSONValue {
        if type == "string" {
            let text = try string(keep: keep)
            return keep ? .string(text) : .null
        }
        if type == "array" {
            let inner = ggufTypes[try integer(UInt32.self)]
            let count = try integer(UInt64.self)
            guard let inner, inner != "array" else { throw BlackTeamError("Unsupported GGUF array.") }
            let retained = keep ? min(64, count) : 0
            var out: [JSONValue] = []
            for _ in 0..<retained { out.append(try value(inner, keep: true)) }
            let remaining = count - retained
            if let width = ggufSizes[inner] {
                guard remaining <= UInt64(ggufLimit / width) else { throw BlackTeamError("GGUF metadata is larger than expected.") }
                try skip(Int(remaining) * width)
            } else {
                for _ in 0..<remaining { _ = try string(keep: false) }
            }
            return keep ? .array(out) : .null
        }
        if keep { return try scalar(type) }
        try skip(ggufSizes[type]!)
        return .null
    }

    guard try integer(UInt32.self) == 0x46554747 else { throw BlackTeamError("Not a GGUF file.") }
    let version = Int(try integer(UInt32.self))
    if ![2, 3].contains(version) { throw BlackTeamError("Unsupported GGUF version.") }
    let tensors = try integer(UInt64.self)
    let pairs = try integer(UInt64.self)
    if pairs > 100000 { throw BlackTeamError("GGUF metadata is larger than expected.") }
    var metadata: [String: JSONValue] = [:]
    for _ in 0..<pairs {
        let key = try string()
        guard let type = ggufTypes[try integer(UInt32.self)] else { throw BlackTeamError("Unsupported GGUF value type.") }
        let keep = wanted?(key) ?? true
        let read = try value(type, keep: keep)
        if keep { metadata[key] = read }
    }
    let found = GGUFMetadata(version: version, metadata: metadata)
    guard sizeTensors(metadata), tensors > 0 else { return (found, fileBytes, 0) }

    let alignment = metadata["general.alignment"].map { $0.double.flatMap(Int.init(exactly:)) ?? 0 } ?? 32
    guard alignment > 0, alignment <= ggufLimit, alignment.nonzeroBitCount == 1 else {
        throw BlackTeamError("Invalid GGUF tensor alignment.")
    }
    var offsets = Set<Int>()
    var lazyOffset: Int?
    for _ in 0..<tensors {
        let name = try string()
        let dimensions = try integer(UInt32.self)
        guard (1...4).contains(dimensions) else { throw BlackTeamError("Invalid GGUF tensor dimensions.") }
        try skip(Int(dimensions) * 8 + 4) // Shape and GGML type.
        guard let offset = Int(exactly: try integer(UInt64.self)), offset % alignment == 0, offsets.insert(offset).inserted else {
            throw BlackTeamError("Invalid GGUF tensor offset.")
        }
        if name == "per_layer_token_embd.weight" {
            guard lazyOffset == nil else { throw BlackTeamError("The GGUF has duplicate lazy embedding tensors.") }
            lazyOffset = offset
        }
    }
    let dataStart = at + (alignment - at % alignment) % alignment
    let dataBytes = fileBytes - dataStart
    guard offsets.max().map({ $0 < dataBytes }) ?? true else {
        throw BlackTeamError("A GGUF tensor offset exceeds its shard's data.")
    }
    guard let lazyOffset else { return (found, fileBytes, 0) }
    let end = offsets.lazy.filter { $0 > lazyOffset }.min() ?? dataBytes
    return (found, fileBytes, end - lazyOffset)
}

/// The few facts Black Team uses to start a model well.
public struct ModelDescription: Equatable, Codable, Sendable {
    public var name: String
    public var architecture: String
    public var sizeLabel: String
    public var trainingContext: Int?
    public var layers: Int?
    public var experts: Int?
}

public func describeModel(_ file: String) throws -> ModelDescription {
    let pattern = try! NSRegularExpression(pattern: #"^general\.(name|architecture|basename|size_label|finetune|file_type)$|^[a-z0-9_]+\.(context_length|block_count|vocab_size|expert_count)$"#)
    let found = try readMetadata(file, wanted: { key in
        pattern.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil
    })
    let metadata = found.metadata
    func text(_ key: String) -> String {
        switch metadata[key] {
        case .string(let value)?: return value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .number(let value)?: return value.rounded() == value ? String(Int(value)) : String(value)
        case .bool(let value)?: return value ? "true" : ""
        default: return ""
        }
    }
    let architecture = metadata["general.architecture"]?.string ?? ""
    func number(_ key: String) -> Int? {
        guard let value = metadata["\(architecture).\(key)"]?.double, value.rounded() == value, abs(value) <= 9_007_199_254_740_991 else { return nil }
        return Int(value)
    }
    return ModelDescription(name: text("general.name"), architecture: architecture, sizeLabel: text("general.size_label"),
                            trainingContext: number("context_length"), layers: number("block_count"), experts: number("expert_count"))
}
