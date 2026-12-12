import AppKit
import CoreText

/// One shaped diff line: the line-number gutter, and the code as one Core Text line.
/// Code wider than the pane wraps onto more lines under the code column, never under the gutter.
final class DiffLineLayout: @unchecked Sendable {
    let gutter: CTLine
    let selectedGutter: CTLine
    let body: CTLine
    let bodyWidth: CGFloat
    /// Words that changed against the paired line, tinted more strongly than the row.
    let emphasis: [NSRange]
    private let text: NSAttributedString

    init(_ value: NSAttributedString, gutterLength: Int, emphasis: [NSRange] = []) {
        self.emphasis = emphasis
        let split = min(gutterLength, value.length)
        let code = value.attributedSubstring(from: NSRange(location: split, length: value.length - split))
        let number = NSMutableAttributedString(attributedString: value.attributedSubstring(from: NSRange(location: 0, length: split)))
        gutter = CTLineCreateWithAttributedString(number)
        number.addAttribute(.foregroundColor, value: CodeTheme.selectedNumber, range: NSRange(location: 0, length: split))
        selectedGutter = CTLineCreateWithAttributedString(number)
        body = CTLineCreateWithAttributedString(code)
        bodyWidth = CGFloat(CTLineGetTypographicBounds(body, nil, nil, nil))
        text = code
    }

    var textLength: Int { text.length }
    var cost: Int { text.length * 24 + 256 }

    /// The identifier (letters, digits, `_`, `$`) at or just before a UTF-16 offset in the code.
    func identifier(around offset: Int) -> String? {
        let code = text.string as NSString
        func word(_ index: Int) -> Bool {
            let c = code.character(at: index)
            return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36
        }
        var index = min(max(offset, 0), code.length)
        if index < code.length && word(index) {} else if index > 0 && word(index - 1) { index -= 1 } else { return nil }
        var low = index, high = index + 1
        while low > 0 && word(low - 1) { low -= 1 }
        while high < code.length && word(high) { high += 1 }
        let name = code.substring(with: NSRange(location: low, length: high - low))
        return ReferenceScanner.isIdentifier(name) ? name : nil
    }

    /// The code broken into lines no wider than `width`.
    func lines(width: CGFloat) -> [CTLine] {
        guard bodyWidth > width else { return [body] }
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        return Self.breaks(text, width: width, typesetter: typesetter).map { CTTypesetterCreateLine(typesetter, $0) }
    }

    /// Breaks prefer word boundaries and fall back to splitting a long word, the way a
    /// wrapping code view does. Only fonts affect breaks, so colors may be left out.
    static func breaks(_ text: NSAttributedString, width: CGFloat,
                       typesetter: CTTypesetter? = nil) -> [CFRange] {
        guard width > 0, text.length > 0 else { return [CFRange(location: 0, length: text.length)] }
        let typesetter = typesetter ?? CTTypesetterCreateWithAttributedString(text)
        var ranges: [CFRange] = []
        var start = 0
        while start < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(width)))
            ranges.append(CFRange(location: start, length: count))
            start += count
        }
        return ranges
    }
}

/// One coordinator owns one snapshot's layouts. NSCache supports concurrent reads
/// and writes; each immutable layout can be drawn as soon as it is published.
final class DiffLineLayouts: @unchecked Sendable {
    private final class LineCount {
        let width: CGFloat
        let count: Int
        init(width: CGFloat, count: Int) { self.width = width; self.count = count }
    }

    private let lines = NSCache<NSNumber, DiffLineLayout>()
    private let counts = NSCache<NSNumber, LineCount>()
    let fontSize: CGFloat

    init(fontSize: CGFloat = CodeTheme.defaultFontSize) {
        self.fontSize = fontSize
        lines.totalCostLimit = 12 << 20
        lines.countLimit = 4096
        counts.countLimit = 8192
    }

    private func key(_ file: Int, _ line: Int) -> NSNumber { NSNumber(value: (UInt64(file) << 32) | UInt64(line)) }

    func layout(file: Int, line: Int, snapshot: ReviewSnapshot, column: DiffColumn = .unified) -> DiffLineLayout {
        let key = key(file, line * 3 + column.rawValue)
        if let cached = lines.object(forKey: key) { return cached }
        let digits = snapshot.lineDigits[file]
        let value = snapshot.lines[file][line].attributed(path: snapshot.files[file].filename, digits: digits,
                                                          fontSize: fontSize, separator: snapshot.separators[file][line], column: column)
        let shaped = DiffLineLayout(value, gutterLength: CodeTheme.gutterColumns(digits),
                                    emphasis: snapshot.emphasis[file][line] ?? [])
        lines.setObject(shaped, forKey: key, cost: shaped.cost)
        return shaped
    }

    /// How many screen lines a patch line takes when its code may be `width` points wide.
    /// Lines that surely fit are answered from their column bound without any Core Text work.
    func lineCount(file: Int, line: Int, snapshot: ReviewSnapshot, width: CGFloat) -> Int {
        // Section separators stay one line; a long label is shortened instead.
        if snapshot.lines[file][line].kind == .hunk { return 1 }
        if CGFloat(snapshot.columns[file][line]) * CodeTheme.advance(for: fontSize) <= width { return 1 }
        let key = key(file, line)
        if let cached = counts.object(forKey: key), cached.width == width { return cached.count }
        let patch = snapshot.lines[file][line]
        let count: Int
        if let shaped = lines.object(forKey: self.key(file, line * 3)) {
            count = shaped.bodyWidth <= width ? 1 : shaped.lines(width: width).count
        } else {
            // Measure plain code: syntax colors never move a line break.
            let marked = patch.kind != .note
            let code = NSAttributedString(string: marked ? String(patch.text.dropFirst()) : patch.text,
                                          attributes: [.font: CodeTheme.font(size: fontSize)])
            count = DiffLineLayout.breaks(code, width: width).count
        }
        counts.setObject(LineCount(width: width, count: count), forKey: key)
        return count
    }
}
