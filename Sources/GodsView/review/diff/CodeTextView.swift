import AppKit
import SwiftUI

struct PatchLine: Equatable, Sendable {
    enum Kind: Sendable { case context, addition, deletion, hunk, note }
    let text: String
    let old: Int?
    let new: Int?
    let kind: Kind

    static func parse(_ patch: String) -> [Self] {
        var old = 0, new = 0
        return patch.components(separatedBy: "\n").map { line in
            var kind = Kind.context
            var before: Int?, after: Int?
            if line.hasPrefix("@@") {
                let fields = line.split(separator: " ")
                if fields.count >= 3 {
                    old = Int(fields[1].dropFirst().prefix(while: \.isNumber)) ?? 0
                    new = Int(fields[2].dropFirst().prefix(while: \.isNumber)) ?? 0
                }
                kind = .hunk
            } else if line.hasPrefix("-") {
                kind = .deletion
                before = old
                old += 1
            } else if line.hasPrefix("+") {
                kind = .addition
                after = new
                new += 1
            } else if line.hasPrefix(" ") {
                before = old
                after = new
                old += 1
                new += 1
            } else { kind = .note }
            return Self(text: line, old: before, new: after, kind: kind)
        }
    }
}

extension PatchLine {
    var fill: NSColor? {
        switch kind {
        case .addition: CodeTheme.additionFill
        case .deletion: CodeTheme.deletionFill
        case .hunk: CodeTheme.separatorFill
        default: nil
        }
    }
    private static let gutterColor = CodeTheme.gutterText
    private static let codeColor = CodeTheme.text

    /// One right-aligned number column: the new line, or the old line for deletions. Like T3
    /// Code there is no +/− column: the number takes the change color and the edge bar is
    /// solid for additions and dashed for deletions, so changes do not rely on color alone.
    private func gutter(_ width: Int, column: DiffColumn) -> String {
        let number = column == .old || kind == .deletion ? old : (new ?? old)
        let digits = number.map(String.init) ?? ""
        return String(repeating: " ", count: max(0, width - digits.utf8.count)) + digits + "  "
    }

    /// "@@ -8,14 +8,15 @@ context" reads as "Lines 8–22 (was 8–21)  ·  context". New and deleted
    /// files have an empty side, which reads as "Added lines …" or "Removed lines …".
    var hunkTitle: String {
        let fields = text.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
        guard fields.count >= 3, fields[0] == "@@" else { return text }
        func range(_ field: Substring) -> (start: Int, count: Int)? {
            let parts = field.dropFirst().split(separator: ",")
            guard let start = parts.first.flatMap({ Int($0) }) else { return nil }
            return (start, parts.count > 1 ? Int(parts[1]) ?? 1 : 1)
        }
        func span(_ r: (start: Int, count: Int)) -> String {
            r.count <= 1 ? "\(r.start)" : "\(r.start)–\(r.start + r.count - 1)"
        }
        guard let old = range(fields[1]), let new = range(fields[2]) else { return text }
        var title: String
        if new.count == 0 { title = "Removed " + (old.count == 1 ? "line " : "lines ") + span(old) }
        else if old.count == 0 { title = "Added " + (new.count == 1 ? "line " : "lines ") + span(new) }
        else {
            title = (new.count == 1 ? "Line " : "Lines ") + span(new)
            if span(old) != span(new) { title += " (was \(span(old)))" }
        }
        if let close = text.range(of: "@@", range: text.index(text.startIndex, offsetBy: 2)..<text.endIndex) {
            let context = text[close.upperBound...].trimmingCharacters(in: .whitespaces)
            if !context.isEmpty { title += "  ·  " + context }
        }
        return title
    }

    var code: String {
        kind == .context || isChange ? String(text.dropFirst()) : text
    }

    /// Both patch coordinates, for the row tooltip; the gutter shows one number to stay narrow.
    var coordinates: String? {
        switch kind {
        case .addition: new.map { "New line \($0) (added)" }
        case .deletion: old.map { "Old line \($0) (removed)" }
        case .context: "Old line \(old ?? 0) · New line \(new ?? 0)"
        default: nil
        }
    }

    /// What VoiceOver reads for a diff row: change type, line numbers, then the code.
    var spokenLabel: String {
        let body = kind == .addition || kind == .deletion || kind == .context ? String(text.dropFirst()) : text
        switch kind {
        case .addition: return "Added, new line \(new ?? 0): " + body
        case .deletion: return "Removed, old line \(old ?? 0): " + body
        case .context: return "Old line \(old ?? 0), new line \(new ?? 0): " + body
        case .hunk: return "Hunk, " + hunkTitle
        case .note: return text
        }
    }

    func attributed(path: String, digits: Int = CodeTheme.numberColumns,
                    fontSize: CGFloat = CodeTheme.defaultFontSize, separator: String? = nil, column: DiffColumn = .unified) -> NSAttributedString {
        let hunkTitle = separator ?? self.hunkTitle
        // One number column, then the code. Copy and comments still use the raw patch line.
        let marked = kind == .addition || kind == .deletion || kind == .context
        let body = marked ? String(text.dropFirst()) : (kind == .hunk ? hunkTitle : text)
        let gutter = kind == .hunk ? String(repeating: " ", count: CodeTheme.gutterColumns(digits)) : self.gutter(digits, column: column)
        let result = NSMutableAttributedString(string: gutter + body, attributes: [
            .font: CodeTheme.font(size: fontSize), .foregroundColor: kind == .hunk ? CodeTheme.separatorText : Self.codeColor
        ])
        let gutterColor = kind == .addition ? CodeTheme.additionNumber : (kind == .deletion ? CodeTheme.deletionNumber : Self.gutterColor)
        let gutterLength = (gutter as NSString).length
        result.addAttribute(.foregroundColor, value: gutterColor, range: NSRange(location: 0, length: gutterLength))
        if kind == .hunk {
            let bodyRange = NSRange(location: gutterLength, length: (hunkTitle as NSString).length)
            result.addAttribute(.font, value: CodeTheme.separatorFont, range: bodyRange)
        } else { CodeColors.apply(to: result, path: path, startOffset: gutterLength) }
        return result
    }

    /// An upper bound on the code's width in monospaced columns (the gutter is not counted).
    /// A tab may advance up to eight columns and any non-ASCII character up to two. Hunk
    /// titles use a proportional font, so they are counted twice over.
    var columnBound: Int {
        let marked = kind == .addition || kind == .deletion || kind == .context
        let body = kind == .hunk ? hunkTitle : (marked ? String(text.dropFirst()) : text)
        var columns = 0
        for unit in body.utf8 {
            // UTF-8 continuation bytes (0x80–0xBF) belong to a character already counted.
            columns += unit == 9 ? 8 : (unit < 0x80 ? 1 : (unit >= 0xC0 ? 2 : 0))
        }
        return kind == .hunk ? columns * 2 : columns
    }

    var isChange: Bool { kind == .addition || kind == .deletion }
}

extension PatchLine.Kind {
    var wordFill: NSColor {
        self == .addition ? CodeTheme.additionWord : CodeTheme.deletionWord
    }

    var gutterFill: NSColor {
        self == .addition ? CodeTheme.additionGutter : CodeTheme.deletionGutter
    }

    func drawEdge(in box: NSRect, flipped: Bool) {
        if self == .addition {
            CodeTheme.additionNumber.setFill()
            box.fill()
        } else if self == .deletion {
            CodeTheme.deletionStripe.setFill()
            box.fill()
            CodeTheme.deletionNumber.setFill()
            for offset in stride(from: CGFloat(0), to: box.height, by: 2) {
                let y = flipped ? box.minY + offset : box.maxY - offset - 1
                NSRect(x: box.minX, y: y, width: box.width, height: 1).intersection(box).fill()
            }
        }
    }
}

private let lineFill = NSAttributedString.Key("GodsViewLineFill")
private let changeKind = NSAttributedString.Key("GodsViewChangeKind")

private final class PatchTextView: NSTextView {
    var commentForRows: ((ClosedRange<Int>) -> FileCommentTarget?)?
    var gutterWidth: CGFloat = 0
    var compose: ((FileCommentTarget) -> Void)?
    var findReferences: ((String) -> Void)?
    private var menuTarget: FileCommentTarget?
    private var menuName: String?

    /// The selected name, or else the name under the click. `selection` is the reader's
    /// selection from before AppKit opened the menu (it may select the clicked word).
    private func name(for event: NSEvent, selection: NSRange) -> String? {
        let text = string as NSString
        if selection.length > 0, NSMaxRange(selection) <= text.length {
            let picked = text.substring(with: selection).trimmingCharacters(in: .whitespaces)
            return ReferenceScanner.isIdentifier(picked) ? picked : nil
        }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard index != NSNotFound, text.length > 0 else { return nil }
        func word(_ i: Int) -> Bool {
            let c = text.character(at: i)
            return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36
        }
        var low = min(index, text.length), high = low
        while low > 0 && word(low - 1) { low -= 1 }
        while high < text.length && word(high) { high += 1 }
        guard high > low else { return nil }
        let picked = text.substring(with: NSRange(location: low, length: high - low))
        return ReferenceScanner.isIdentifier(picked) ? picked : nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // TextKit may select the word beneath a secondary click as it constructs
        // its menu. Keep the explicit range the reviewer selected before that click.
        let selection = selectedRanges
        let menu = super.menu(for: event) ?? NSMenu()
        menuName = findReferences == nil ? nil
            : name(for: event, selection: selection.first?.rangeValue ?? NSRange(location: 0, length: 0))
        if let menuName {
            menu.insertItem(.separator(), at: 0)
            let find = menu.insertItem(withTitle: "Find References to “\(menuName)”", action: #selector(findMenuName), keyEquivalent: "", at: 0)
            find.target = self
        }
        guard selection.count == 1 else { return menu }
        let original = selection[0].rangeValue
        if original.length > 0 && selectedRange() != original { setSelectedRange(original) }
        let range = selectedRange(), text = string as NSString
        guard range.length > 0, NSMaxRange(range) <= text.length else { return menu }
        // Convert the native UTF-16 selection only when the user opens its menu.
        var index = 0, row = 0, first = 0
        while index < NSMaxRange(range) {
            let end = text.lineRange(for: NSRange(location: index, length: 0)).upperBound
            if index <= range.location && range.location < end { first = row }
            index = end
            row += 1
        }
        menuTarget = commentForRows?(first...(row - 1))
        if menuTarget != nil {
            menu.insertItem(.separator(), at: 0)
            let entry = menu.insertItem(withTitle: "Comment on selected lines…", action: #selector(commentSelection), keyEquivalent: "", at: 0)
            entry.target = self
        }
        return menu
    }

    @objc private func commentSelection() {
        if let menuTarget { compose?(menuTarget) }
    }

    @objc private func findMenuName() {
        if let menuName { findReferences?(menuName) }
    }

    override func draw(_ dirtyRect: NSRect) {
        if let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 {
            let origin = textContainerOrigin
            let box = dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = layoutManager.glyphRange(forBoundingRect: box, in: textContainer)
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
                guard range.length > 0 else { return }
                let index = layoutManager.characterIndexForGlyph(at: range.location)
                if let fill = storage.attribute(lineFill, at: index, effectiveRange: nil) as? NSColor {
                    fill.setFill()
                    NSRect(x: dirtyRect.minX, y: fragment.minY + origin.y,
                           width: dirtyRect.width, height: fragment.height).intersection(dirtyRect).fill()
                }
                if let kind = storage.attribute(changeKind, at: index, effectiveRange: nil) as? PatchLine.Kind {
                    let y = fragment.minY + origin.y
                    kind.gutterFill.setFill()
                    NSRect(x: 0, y: y, width: self.gutterWidth, height: fragment.height).intersection(dirtyRect).fill()
                    kind.drawEdge(in: NSRect(x: 0, y: y, width: CodeTheme.edge, height: fragment.height), flipped: self.isFlipped)
                }
            }
        }
        super.draw(dirtyRect)
    }
}

/// Only immutable attributed strings cross from the formatter to AppKit.
private final class PreparedFileText: @unchecked Sendable {
    let value: NSAttributedString
    let gutterWidth: CGFloat
    private init(_ value: NSMutableAttributedString, gutterWidth: CGFloat) {
        self.value = NSAttributedString(attributedString: value)
        self.gutterWidth = gutterWidth
    }

    static func make(_ text: String, path: String, mode: FileMode, fontSize: CGFloat = CodeTheme.defaultFontSize) -> PreparedFileText? {
        let base: [NSAttributedString.Key: Any] = [.font: CodeTheme.font(size: fontSize), .foregroundColor: CodeTheme.text]
        let content = NSMutableAttributedString()
        var gutterWidth: CGFloat = 0
        if mode == .source {
            content.append(NSAttributedString(string: text, attributes: base))
            CodeColors.apply(to: content, path: path)
        } else {
            let lines = PatchLine.parse(text)
            let digits = CodeTheme.digits(for: lines.reduce(0) { max($0, $1.old ?? 0, $1.new ?? 0) })
            let gutterLength = CodeTheme.gutterColumns(digits)
            gutterWidth = CodeTheme.gutterWidth(digits, fontSize: fontSize)
            let emphasis = WordDiff.emphasis(lines)
            for (index, line) in lines.enumerated() {
                if Task.isCancelled { return nil }
                let start = content.length
                content.append(line.attributed(path: path, digits: digits, fontSize: fontSize))
                content.append(NSAttributedString(string: "\n", attributes: base))
                if let fill = line.fill {
                    content.addAttribute(lineFill, value: fill, range: NSRange(location: start, length: content.length - start))
                }
                if line.isChange {
                    content.addAttribute(changeKind, value: line.kind, range: NSRange(location: start, length: content.length - start))
                    for range in emphasis[index] ?? [] {
                        let location = start + gutterLength + range.location
                        content.addAttribute(.backgroundColor, value: line.kind.wordFill,
                                             range: NSRange(location: location, length: range.length))
                    }
                }
            }
        }
        // A steady line rhythm reads more calmly than TextKit's tight default leading.
        let whole = NSRange(location: 0, length: content.length)
        content.addAttribute(.paragraphStyle, value: CodeTheme.paragraph(for: fontSize), range: whole)
        content.addAttribute(.baselineOffset, value: CodeTheme.baselineOffset(for: fontSize), range: whole)
        return Task.isCancelled ? nil : PreparedFileText(content, gutterWidth: gutterWidth)
    }
}

// TextKit provides native selection, horizontal scrolling and incremental Find.
struct CodeTextView: NSViewRepresentable {
    let text: String
    let path: String
    let mode: FileMode
    let identity: String
    var fontSize: CGFloat = CodeTheme.defaultFontSize
    var commentForRows: ((ClosedRange<Int>) -> FileCommentTarget?)? = nil
    var compose: ((FileCommentTarget) -> Void)? = nil
    var findReferences: ((String) -> Void)? = nil
    var findOnOpen: (() -> Void)? = nil

    final class Coordinator {
        var identity: String?
        fileprivate var formatting: Task<PreparedFileText?, Never>?
        @MainActor fileprivate static let rendered: NSCache<NSString, PreparedFileText> = {
            let cache = NSCache<NSString, PreparedFileText>()
            cache.totalCostLimit = 24 << 20
            cache.countLimit = 32
            return cache
        }()
        var observer: NSObjectProtocol?
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = CodeTheme.background
        let view = PatchTextView(frame: .zero)
        view.layoutManager?.allowsNonContiguousLayout = true
        view.isEditable = false
        view.isRichText = false
        view.isSelectable = true
        view.selectedTextAttributes = [.backgroundColor: CodeTheme.textSelection]
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 5, height: 10)
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = view.maxSize
        view.autoresizingMask = [.width]
        scroll.documentView = view
        context.coordinator.observer = NotificationCenter.default.addObserver(forName: .findReviewText, object: nil, queue: .main) { [weak view] _ in
            MainActor.assumeIsolated {
                guard let view, view.window?.attachedSheet == nil else { return }
                view.window?.makeFirstResponder(view)
                let sender = NSMenuItem()
                sender.tag = NSTextFinder.Action.showFindInterface.rawValue
                view.performTextFinderAction(sender)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? PatchTextView else { return }
        view.commentForRows = commentForRows
        view.compose = compose
        view.findReferences = findReferences
        let renderIdentity = "\(identity)@\(Int(fontSize))"
        guard context.coordinator.identity != renderIdentity else { return }
        context.coordinator.identity = renderIdentity
        let coordinator = context.coordinator
        coordinator.formatting?.cancel()
        let key = (renderIdentity + "/" + path) as NSString
        func install(_ buffer: PreparedFileText) {
            view.gutterWidth = buffer.gutterWidth
            if mode == .diff {
                let padding = view.textContainer?.lineFragmentPadding ?? 0
                view.textContainerInset.width = CodeTheme.inset(for: fontSize) - padding
            }
            view.textStorage?.setAttributedString(buffer.value)
            view.setSelectedRange(NSRange(location: 0, length: 0))
            view.scrollRangeToVisible(NSRange(location: 0, length: 0))
            if let findOnOpen {
                DispatchQueue.main.async {
                    findOnOpen()
                    NotificationCenter.default.post(name: .findReviewText, object: nil)
                }
            }
        }
        if let cached = Coordinator.rendered.object(forKey: key) {
            install(cached)
            return
        }
        view.string = ""
        let worker = Task.detached(priority: .userInitiated) { [text, path, mode, fontSize] in
            PreparedFileText.make(text, path: path, mode: mode, fontSize: fontSize)
        }
        coordinator.formatting = worker
        Task { @MainActor in
            guard let buffer = await worker.value, coordinator.identity == renderIdentity, !worker.isCancelled else { return }
            Coordinator.rendered.setObject(buffer, forKey: key, cost: buffer.value.length * 24 + 128)
            install(buffer)
        }
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) {
        coordinator.identity = nil
        coordinator.formatting?.cancel()
    }
}

extension Notification.Name {
    static let findReviewText = Notification.Name("findReviewText")
    /// Opens the line comment composer for the selected diff rows (menu command and shortcut).
    static let commentOnSelectedLines = Notification.Name("commentOnSelectedLines")
}
