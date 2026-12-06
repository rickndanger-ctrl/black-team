import Foundation

/// Tolerant text matching for `edit`. Every tier returns a range in the original `content` and a
/// replacement that is ready to write, so an edit never silently changes text the model did not target.
public enum FuzzyEdit {
    public struct MatchResult: Equatable {
        public let range: Range<String.Index>
        public let replacement: String
        public let strategy: String

        public init(range: Range<String.Index>, replacement: String, strategy: String) {
            self.range = range; self.replacement = replacement; self.strategy = strategy
        }
    }

    public enum MatchOutcome: Equatable {
        case unique(MatchResult)
        case ambiguous(count: Int, strategy: String)
        case identical
        case none
    }

    public static func match(in content: String, old: String, new: String) -> MatchOutcome {
        guard old != new else { return .identical }

        // Tier 1: the exact, non-overlapping occurrences a plain edit has always used.
        let exact = exactRanges(of: old, in: content)
        if exact.count == 1 { return .unique(MatchResult(range: exact[0], replacement: new, strategy: "exact")) }
        if exact.count > 1 { return .ambiguous(count: exact.count, strategy: "exact") }

        // Tier 2: the same text written with the other line endings.
        let contentCRLF = content.contains("\r\n"), oldCRLF = old.contains("\r\n")
        if contentCRLF != oldCRLF {
            let probeOld = contentCRLF ? toCRLF(old) : toLF(old)
            let probeNew = contentCRLF ? toCRLF(new) : toLF(new)
            let found = exactRanges(of: probeOld, in: content)
            if found.count == 1 { return .unique(MatchResult(range: found[0], replacement: probeNew, strategy: "crlf")) }
            if found.count > 1 { return .ambiguous(count: found.count, strategy: "crlf") }
        }

        // Tier 3: whole lines whose text agrees once leading indentation is allowed to shift.
        if let indentation = indentationMatch(in: content, old: old, new: new) { return indentation }

        // Tier 4: typographic characters the model dictated but the file wrote as ASCII.
        if let unicode = unicodeMatch(in: content, old: old, new: new) { return unicode }

        return .none
    }

    // MARK: Tiers

    /// Occurrences counted left to right without overlap, as Data.range(of:in:) did before.
    private static func exactRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        guard !needle.isEmpty else { return [] }
        var found: [Range<String.Index>] = []
        var cursor = haystack.startIndex
        while cursor < haystack.endIndex, let range = haystack.range(of: needle, range: cursor..<haystack.endIndex) {
            found.append(range)
            cursor = range.upperBound
        }
        return found
    }

    /// Adds a CR before every LF that is not already part of CRLF. Swift treats CRLF as one
    /// `Character`, so line endings are compared at the scalar level.
    private static func toCRLF(_ text: String) -> String {
        var out = ""
        var afterCR = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" && !afterCR { out.unicodeScalars.append("\r") }
            out.unicodeScalars.append(scalar)
            afterCR = scalar == "\r"
        }
        return out
    }

    /// Drops the CR of every CRLF; a lone CR is left alone.
    private static func toLF(_ text: String) -> String {
        var out = ""
        var iterator = text.unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            if scalar == "\r" {
                if let next = iterator.next() {
                    out.unicodeScalars.append(next == "\n" ? next : scalar)
                    if next != "\n" { out.unicodeScalars.append(next) }
                } else {
                    out.unicodeScalars.append(scalar)
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private struct Line {
        let range: Range<String.Index>
        let leadingSpaces: Int
        let core: Substring
        var isBlank: Bool { core.isEmpty }
    }

    private static func makeLine(_ text: String, _ range: Range<String.Index>) -> Line {
        let slice = text[range]
        var first = slice.startIndex
        while first < slice.endIndex && slice[first] == " " { first = slice.index(after: first) }
        var last = slice.endIndex
        while last > first {
            let previous = slice.index(before: last)
            if slice[previous] == " " || slice[previous] == "\t" { last = previous } else { break }
        }
        return Line(range: range, leadingSpaces: slice[slice.startIndex..<first].count, core: slice[first..<last])
    }

    /// Split on LF into full lines. A trailing LF is a separator, not an extra empty line.
    private static func lines(_ text: String) -> [Line] {
        var result: [Line] = []
        var start = text.startIndex
        var cursor = start
        while cursor < text.endIndex {
            if text[cursor] == "\n" {
                result.append(makeLine(text, start..<cursor))
                cursor = text.index(after: cursor)
                start = cursor
            } else {
                cursor = text.index(after: cursor)
            }
        }
        if start < text.endIndex { result.append(makeLine(text, start..<text.endIndex)) }
        return result
    }

    private static func indentationMatch(in content: String, old: String, new: String) -> MatchOutcome? {
        let wanted = lines(old)
        guard !wanted.isEmpty, wanted.contains(where: { !$0.isBlank }) else { return nil }
        let available = lines(content)
        guard wanted.count <= available.count else { return nil }

        var matches: [(range: Range<String.Index>, delta: Int)] = []
        for start in 0...(available.count - wanted.count) {
            var delta: Int?
            var agrees = true
            for (offset, line) in wanted.enumerated() {
                let candidate = available[start + offset]
                guard candidate.core == line.core else { agrees = false; break }
                if candidate.isBlank { continue }
                let shift = candidate.leadingSpaces - line.leadingSpaces
                if let expected = delta {
                    if expected != shift { agrees = false; break }
                } else {
                    delta = shift
                }
            }
            guard agrees, let shift = delta else { continue }
            let first = available[start].range.lowerBound
            let last = available[start + wanted.count - 1].range.upperBound
            matches.append((first..<last, shift))
        }
        if matches.isEmpty { return nil }
        if matches.count > 1 { return .ambiguous(count: matches.count, strategy: "indentation") }
        let match = matches[0]
        return .unique(MatchResult(range: match.range, replacement: reindent(new, by: match.delta), strategy: "indentation"))
    }

    /// Moves every non-blank line of the replacement by the same indent the file uses.
    private static func reindent(_ text: String, by delta: Int) -> String {
        guard delta != 0 else { return text }
        let rewritten = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var first = line.startIndex
            while first < line.endIndex && line[first] == " " { first = line.index(after: first) }
            var last = line.endIndex
            while last > first {
                let previous = line.index(before: last)
                if line[previous] == " " || line[previous] == "\t" { last = previous } else { break }
            }
            if first == last { return String(line) }
            if delta > 0 { return String(repeating: " ", count: delta) + String(line) }
            let removed = min(-delta, first.utf16Offset(in: line))
            return String(repeating: " ", count: first.utf16Offset(in: line) - removed) + String(line[first...])
        }
        return rewritten.joined(separator: "\n")
    }

    private static func normalizedCharacters(_ ch: Character) -> [Character] {
        switch ch {
        case "\u{201C}", "\u{201D}": return ["\""]
        case "\u{2018}", "\u{2019}": return ["'"]
        case "\u{2014}": return ["-", "-"]
        case "\u{2013}", "\u{2212}": return ["-"]
        case "\u{2026}": return [".", ".", "."]
        case "\u{00A0}": return [" "]
        default: return [ch]
        }
    }

    private static func characterRanges(of needle: [Character], in haystack: [Character]) -> [Range<Int>] {
        guard !needle.isEmpty, needle.count <= haystack.count else { return [] }
        var found: [Range<Int>] = []
        var cursor = 0
        while cursor + needle.count <= haystack.count {
            if haystack[cursor..<(cursor + needle.count)].elementsEqual(needle) {
                found.append(cursor..<(cursor + needle.count))
                cursor += needle.count
            } else {
                cursor += 1
            }
        }
        return found
    }

    /// Each normalized character remembers the source Character it came from, so a one-to-many
    /// substitution (em dash, ellipsis) still maps back to a range in the untouched file.
    private static func unicodeMatch(in content: String, old: String, new: String) -> MatchOutcome? {
        var normalized: [Character] = []
        var sourceStart: [String.Index] = []
        var sourceEnd: [String.Index] = []
        var index = content.startIndex
        while index < content.endIndex {
            let next = content.index(after: index)
            for piece in normalizedCharacters(content[index]) {
                normalized.append(piece)
                sourceStart.append(index)
                sourceEnd.append(next)
            }
            index = next
        }
        var needle: [Character] = []
        for ch in old { needle.append(contentsOf: normalizedCharacters(ch)) }
        let found = characterRanges(of: needle, in: normalized)
        if found.isEmpty { return nil }
        if found.count > 1 { return .ambiguous(count: found.count, strategy: "unicode") }
        let hit = found[0]
        let range = sourceStart[hit.lowerBound]..<sourceEnd[hit.upperBound - 1]
        return .unique(MatchResult(range: range, replacement: new, strategy: "unicode"))
    }
}
