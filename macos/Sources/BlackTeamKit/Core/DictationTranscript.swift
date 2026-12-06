import Foundation

/// The text of one dictation, kept across the speech recognizer's pauses.
/// The recognizer reports the current stretch of speech over and over as it refines it. After a pause it starts a new
/// stretch from nothing, or ends the stretch as final. Either way what was already said must stay in front of what comes next.
public struct DictationTranscript: Equatable, Sendable {
    /// What was in the box before dictation, plus every stretch that has ended.
    public private(set) var committed: String
    /// The stretch being spoken now, as last reported.
    public private(set) var live = ""

    public init(existing: String = "") { committed = existing.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Everything to show in the box.
    public var text: String { Self.join(committed, live) }

    /// A new report of the current stretch. A report less than half as long as the last one is a new stretch.
    public mutating func heard(_ spoken: String) {
        let spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        if live.count >= 12 && spoken.count * 2 < live.count { endStretch() }
        live = spoken
    }

    /// The recognizer ended this stretch (a final result, or it stopped on silence).
    public mutating func endStretch() {
        committed = Self.join(committed, live)
        live = ""
    }

    static func join(_ a: String, _ b: String) -> String { a.isEmpty ? b : (b.isEmpty ? a : "\(a) \(b)") }
}
