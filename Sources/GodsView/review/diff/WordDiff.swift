import Foundation

/// Finds the words that changed between a removed line and the added line that replaced it,
/// so the diff can tint just those words more strongly, as T3 Code and GitHub do.
enum WordDiff {
    /// Lines longer than this are tinted as a whole; comparing them word by word costs too much.
    static let maximumTokens = 300

    /// For each changed line in a patch, the ranges (UTF-16, relative to the code after the
    /// +/− marker) whose words differ from the paired line. Within each run of removed lines
    /// followed by added lines, the first removed line pairs with the first added line, and so on.
    /// Lines without a partner get no word tint: the whole row is already marked as changed.
    static func emphasis(_ lines: [PatchLine]) -> [Int: [NSRange]] {
        var result: [Int: [NSRange]] = [:]
        var index = 0
        while index < lines.count {
            guard lines[index].kind == .deletion else { index += 1; continue }
            var deletions: [Int] = []
            while index < lines.count, lines[index].kind == .deletion { deletions.append(index); index += 1 }
            var additions: [Int] = []
            while index < lines.count, lines[index].kind == .addition { additions.append(index); index += 1 }
            for (old, new) in zip(deletions, additions) {
                let (removed, added) = compare(String(lines[old].text.dropFirst()), String(lines[new].text.dropFirst()))
                if !removed.isEmpty { result[old] = removed }
                if !added.isEmpty { result[new] = added }
            }
        }
        return result
    }

    /// The changed ranges of `old` and of `new`, from a longest common subsequence of words.
    static func compare(_ old: String, _ new: String) -> (old: [NSRange], new: [NSRange]) {
        let a = tokens(old), b = tokens(new)
        guard a.count <= maximumTokens, b.count <= maximumTokens else { return ([], []) }
        guard !(a.isEmpty && b.isEmpty) else { return ([], []) }
        // lengths[i][j] is the common subsequence length of a[i...] and b[j...].
        var lengths = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lengths[i][j] = a[i].text == b[j].text ? lengths[i + 1][j + 1] + 1 : max(lengths[i + 1][j], lengths[i][j + 1])
            }
        }
        var keepA = Array(repeating: false, count: a.count), keepB = Array(repeating: false, count: b.count)
        var i = 0, j = 0
        while i < a.count && j < b.count {
            if a[i].text == b[j].text { keepA[i] = true; keepB[j] = true; i += 1; j += 1 }
            else if lengths[i + 1][j] >= lengths[i][j + 1] { i += 1 } else { j += 1 }
        }
        return (ranges(a, keep: keepA), ranges(b, keep: keepB))
    }

    private struct Token { let text: Substring; let range: NSRange; let space: Bool }

    /// Words, runs of spaces, and single punctuation characters.
    private static func tokens(_ line: String) -> [Token] {
        var result: [Token] = []
        var start = line.startIndex
        var offset = 0
        func kind(_ c: Character) -> Int { c.isLetter || c.isNumber || c == "_" ? 0 : (c.isWhitespace ? 1 : 2) }
        while start < line.endIndex {
            let first = kind(line[start])
            var end = line.index(after: start)
            if first != 2 { while end < line.endIndex, kind(line[end]) == first { end = line.index(after: end) } }
            let text = line[start..<end]
            let length = text.utf16.count
            result.append(Token(text: text, range: NSRange(location: offset, length: length), space: first == 1))
            offset += length
            start = end
        }
        return result
    }

    /// Merges neighbouring changed words into one range. Spaces between two changed words
    /// join them; spaces at either end of a change are left untinted.
    private static func ranges(_ tokens: [Token], keep: [Bool]) -> [NSRange] {
        var result: [NSRange] = []
        var current: NSRange?
        var pendingSpace: NSRange?
        for (index, token) in tokens.enumerated() {
            // Spaces never end a change, even when both lines share them.
            if token.space {
                if current != nil { pendingSpace = pendingSpace.map { NSUnionRange($0, token.range) } ?? token.range }
            } else if keep[index] {
                if let range = current { result.append(range) }
                current = nil
                pendingSpace = nil
            } else if let range = current {
                current = NSUnionRange(pendingSpace.map { NSUnionRange(range, $0) } ?? range, token.range)
                pendingSpace = nil
            } else {
                current = token.range
            }
        }
        if let current { result.append(current) }
        return result
    }
}

extension PatchLine {
    /// Labels for hunk rows, keyed by line index: how many unchanged lines the patch leaves out
    /// above the hunk, then the function or section context GitHub reports.
    static func separatorTitles(_ lines: [PatchLine]) -> [Int: String] {
        var titles: [Int: String] = [:]
        var previousEnd = 0
        for (index, line) in lines.enumerated() where line.kind == .hunk {
            let fields = line.text.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard fields.count >= 3, fields[0] == "@@" else { continue }
            let parts = fields[2].dropFirst().split(separator: ",")
            guard let start = parts.first.flatMap({ Int($0) }) else { continue }
            let count = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
            let hidden = start - previousEnd - 1
            previousEnd = start + count - 1
            var context = ""
            if let close = line.text.range(of: "@@", range: line.text.index(line.text.startIndex, offsetBy: 2)..<line.text.endIndex) {
                context = line.text[close.upperBound...].trimmingCharacters(in: .whitespaces)
            }
            var title = hidden > 0 ? "\(hidden) unmodified " + (hidden == 1 ? "line" : "lines") : line.hunkTitle
            if hidden > 0 && !context.isEmpty { title += "  ·  " + context }
            titles[index] = title
        }
        return titles
    }
}
