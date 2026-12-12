import Foundation

enum DiffColumn: Int, Hashable, Sendable {
    case unified, old, new
}

struct DiffPresentation: Equatable, Sendable {
    var split = false
    var wraps = true
    var showsWhitespace = true
}

struct DiffDisplayLine: Sendable {
    let old: Int?
    let new: Int?
    let spansColumns: Bool

    init(_ index: Int, spansColumns: Bool = false) {
        old = index
        new = index
        self.spansColumns = spansColumns
    }

    init(old: Int?, new: Int?) {
        self.old = old
        self.new = new
        spansColumns = false
    }

    func index(in column: DiffColumn) -> Int? {
        switch column {
        case .old: old
        case .new: new
        case .unified: new ?? old
        }
    }

    static func make(_ lines: [PatchLine], options: DiffPresentation) -> [Self] {
        if !options.split && options.showsWhitespace { return lines.indices.map { Self($0) } }
        var result: [Self] = []
        var index = 0
        while index < lines.count {
            let start = index
            if lines[index].kind == .hunk { index += 1 }
            while index < lines.count, lines[index].kind != .hunk { index += 1 }
            let slice = start..<index
            if options.showsWhitespace || meaningfulChange(lines, in: slice) {
                result.append(contentsOf: makeHunk(lines, in: slice, split: options.split))
            }
        }
        return result
    }

    private static func meaningfulChange(_ lines: [PatchLine], in range: Range<Int>) -> Bool {
        var hasChanges = false
        var index = range.lowerBound
        while index < range.upperBound {
            guard lines[index].isChange else { index += 1; continue }
            hasChanges = true
            let start = index
            while index < range.upperBound && lines[index].isChange { index += 1 }
            let changes = lines[start..<index]
            let old = changes.filter { $0.kind == .deletion }.map { $0.code.filter { !$0.isWhitespace } }
            let new = changes.filter { $0.kind == .addition }.map { $0.code.filter { !$0.isWhitespace } }
            if old != new { return true }
        }
        return !hasChanges
    }

    private static func makeHunk(_ lines: [PatchLine], in range: Range<Int>, split: Bool) -> [Self] {
        var result: [Self] = []
        var index = range.lowerBound
        while index < range.upperBound {
            if !split || !lines[index].isChange {
                result.append(Self(index, spansColumns: lines[index].kind == .hunk || lines[index].kind == .note))
                index += 1
                continue
            }
            var removed: [Int] = [], added: [Int] = []
            while index < range.upperBound && lines[index].isChange {
                if lines[index].kind == .deletion { removed.append(index) }
                else { added.append(index) }
                index += 1
            }
            for i in 0..<max(removed.count, added.count) {
                result.append(Self(old: i < removed.count ? removed[i] : nil, new: i < added.count ? added[i] : nil))
            }
        }
        return result
    }
}
