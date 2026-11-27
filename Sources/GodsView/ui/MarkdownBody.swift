import SwiftUI

/// The simple HTML GitHub allows in descriptions and comments, turned into Markdown that the
/// native parser understands. Fenced code blocks are left exactly as written.
enum MarkdownHTML {
    /// Stands in for `<br>` until parsing is done; Markdown cannot put a newline in a table cell.
    static let lineBreak = "\u{2028}"

    indirect enum Segment: Equatable {
        case markdown(String)
        /// A `<details>` block: its `<summary>` line and what it hides.
        case details(summary: String, open: Bool, body: [Segment])
    }

    static func segments(_ source: String) -> [Segment] {
        let text = source.replacingOccurrences(of: "(?s)<!--.*?-->", with: "", options: .regularExpression)
        let ns = text as NSString
        let fences = fenceRanges(text)
        let tags = (try? NSRegularExpression(pattern: #"(?i)<details\b[^>]*>|</details\s*>"#))?
            .matches(in: text, range: NSRange(location: 0, length: ns.length))
            .filter { match in !fences.contains { NSIntersectionRange($0, match.range).length > 0 } } ?? []
        var result: [Segment] = []
        var depth = 0, cursor = 0
        var opening: NSTextCheckingResult?
        for tag in tags {
            let closing = ns.substring(with: tag.range).hasPrefix("</")
            if !closing {
                if depth == 0 {
                    appendMarkdown(ns.substring(with: NSRange(location: cursor, length: tag.range.location - cursor)), to: &result)
                    opening = tag
                }
                depth += 1
            } else if depth > 0 {
                depth -= 1
                if depth == 0, let start = opening {
                    let inner = ns.substring(with: NSRange(location: NSMaxRange(start.range), length: tag.range.location - NSMaxRange(start.range)))
                    result.append(details(inner, open: ns.substring(with: start.range).lowercased().contains("open")))
                    cursor = NSMaxRange(tag.range)
                    opening = nil
                }
            }
        }
        if let start = opening {
            // An unclosed <details> keeps everything after it.
            let inner = ns.substring(from: NSMaxRange(start.range))
            result.append(details(inner, open: ns.substring(with: start.range).lowercased().contains("open")))
        } else {
            appendMarkdown(ns.substring(from: cursor), to: &result)
        }
        return result
    }

    private static func details(_ inner: String, open: Bool) -> Segment {
        let ns = inner as NSString
        let summary = try? NSRegularExpression(pattern: #"(?is)^\s*<summary\b[^>]*>(.*?)</summary\s*>"#)
        guard let match = summary?.firstMatch(in: inner, range: NSRange(location: 0, length: ns.length)) else {
            return .details(summary: "Details", open: open, body: segments(inner))
        }
        let title = inline(ns.substring(with: match.range(at: 1))).replacingOccurrences(of: lineBreak, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .details(summary: title.isEmpty ? "Details" : title, open: open,
                        body: segments(ns.substring(from: NSMaxRange(match.range))))
    }

    private static func appendMarkdown(_ text: String, to result: inout [Segment]) {
        let converted = inline(text)
        if !converted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(.markdown(converted)) }
    }

    /// Ranges of fenced code blocks (``` or ~~~), which are never rewritten.
    static func fenceRanges(_ text: String) -> [NSRange] {
        var ranges: [NSRange] = []
        var location = 0
        var open: (start: Int, marker: String)?
        for line in text.components(separatedBy: "\n") {
            let length = (line as NSString).length
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let current = open {
                if trimmed.hasPrefix(current.marker) {
                    ranges.append(NSRange(location: current.start, length: location + length - current.start))
                    open = nil
                }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                open = (location, String(trimmed.prefix(3)))
            }
            location += length + 1
        }
        if let current = open {
            ranges.append(NSRange(location: current.start, length: (text as NSString).length - current.start))
        }
        return ranges
    }

    private static let tagNames = "p|div|span|sub|sup|center|picture|source|summary|details|ins|del|u|small|big|section|article|h[1-6]|ul|ol|li|table|thead|tbody|tfoot|tr|td|th|blockquote|pre|font|dl|dt|dd|video"
    private static let rules: [(NSRegularExpression, String)] = [
        (#"(?i)<br\s*/?>"#, lineBreak),
        (#"(?i)<hr\s*/?>"#, "\n\n---\n\n"),
        (#"(?is)<kbd>(.*?)</kbd>"#, "`$1`"),
        (#"(?is)<a\b[^>]*?href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a\s*>"#, "[$2]($1)"),
        (#"(?i)</?(?:b|strong)>"#, "**"),
        (#"(?i)</?(?:i|em)>"#, "_"),
        (#"(?i)</?code>"#, "`"),
        ("(?i)</?(?:\(tagNames))\\b[^<>]*>", ""),
    ].compactMap { pattern, template in (try? NSRegularExpression(pattern: pattern)).map { ($0, template) } }
    private static let image = try? NSRegularExpression(pattern: #"(?i)<img\b[^>]*>"#)
    private static func attribute(_ name: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: "(?i)\\b\(name)\\s*=\\s*[\"']([^\"']*)[\"']")
    }
    private static let source = attribute("src"), alternative = attribute("alt")

    /// Inline HTML to Markdown, outside fenced code. Unknown text such as `Array<String>` is kept.
    static func inline(_ text: String) -> String {
        let fences = fenceRanges(text)
        guard !fences.isEmpty else { return convert(text) }
        let ns = text as NSString
        var result = "", cursor = 0
        for fence in fences {
            result += convert(ns.substring(with: NSRange(location: cursor, length: fence.location - cursor)))
            result += ns.substring(with: fence)
            cursor = NSMaxRange(fence)
        }
        return result + convert(ns.substring(from: cursor))
    }

    private static func convert(_ text: String) -> String {
        var value = text
        if let image {
            let ns = value as NSString
            var output = "", cursor = 0
            for match in image.matches(in: value, range: NSRange(location: 0, length: ns.length)) {
                let tag = ns.substring(with: match.range)
                let whole = NSRange(location: 0, length: (tag as NSString).length)
                let link = source?.firstMatch(in: tag, range: whole).map { (tag as NSString).substring(with: $0.range(at: 1)) }
                let alt = alternative?.firstMatch(in: tag, range: whole).map { (tag as NSString).substring(with: $0.range(at: 1)) }
                output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                let label = "Image" + ((alt?.isEmpty == false) ? ": " + (alt ?? "") : "")
                output += link.map { "[\(label)](\($0))" } ?? label
                cursor = NSMaxRange(match.range)
            }
            value = output + ns.substring(from: cursor)
        }
        for (expression, template) in rules {
            value = expression.stringByReplacingMatches(in: value, range: NSRange(location: 0, length: (value as NSString).length),
                                                        withTemplate: template)
        }
        return value
    }
}

/// A Markdown table: its rows of cells (the first `headerRows` are headers) and column alignment.
struct MarkdownTable: Equatable {
    let id: Int
    var alignments: [HorizontalAlignment]
    var rows: [[AttributedString]] = []
    var headerRows = 0
    var rowIDs: [Int] = []
}

/// Group native Markdown runs by block so headings, lists, code and tables retain their layout.
struct MarkdownBlock: Identifiable {
    let id: Int
    var text: AttributedString
    var heading = 0
    var listDepth = 0
    var marker: String?
    var quoted = false
    var code = false
    var table: MarkdownTable?

    static func parse(_ source: String, relativeTo url: URL?) -> [Self] {
        guard let document = try? AttributedString(markdown: source, baseURL: url) else {
            return [Self(id: 0, text: AttributedString(source.replacingOccurrences(of: MarkdownHTML.lineBreak, with: "\n")))]
        }
        var blocks: [Self] = []
        for (intent, range) in document.runs[\.presentationIntent] {
            var text = AttributedString(document[range])
            text.presentationIntent = nil
            for (link, span) in text.runs[\.link] where link != nil && !["https", "http", "mailto"].contains(link?.scheme?.lowercased()) {
                text[span].link = nil
            }
            text = Self.breakingLines(text)
            var block = Self(id: blocks.count, text: text)
            var ordinal: Int?, ordered: Bool?
            var table: (id: Int, alignments: [HorizontalAlignment])?, row: Int?, header = false, column: Int?
            for component in intent?.components ?? [] {
                switch component.kind {
                case .header(let level): block.heading = level
                case .codeBlock: block.code = true
                case .blockQuote: block.quoted = true
                case .orderedList: block.listDepth += 1; ordered = ordered ?? true
                case .unorderedList: block.listDepth += 1; ordered = ordered ?? false
                case .listItem(let number): ordinal = ordinal ?? number
                case .table(let columns):
                    table = (component.identity, columns.map {
                        switch $0.alignment {
                        case .center: .center
                        case .right: .trailing
                        default: .leading
                        }
                    })
                case .tableHeaderRow: row = component.identity; header = true
                case .tableRow: row = component.identity
                case .tableCell(let index): column = index
                default: break
                }
            }
            if !block.code {
                // Style inline code spans with a subtle rounded surface tint like T3 Code.
                for (inline, span) in block.text.runs[\.inlinePresentationIntent] where inline?.contains(.code) == true {
                    block.text[span].font = .system(size: 12.5, design: .monospaced)
                    block.text[span].foregroundColor = Ink.text
                    block.text[span].backgroundColor = Color.white.opacity(0.09)
                }
            }
            if let table, let row, let column {
                if blocks.last?.table?.id != table.id {
                    blocks.append(Self(id: blocks.count, text: AttributedString(),
                                       table: MarkdownTable(id: table.id, alignments: table.alignments)))
                }
                var grid = blocks[blocks.count - 1].table!
                if grid.rowIDs.last != row {
                    grid.rowIDs.append(row)
                    grid.rows.append(Array(repeating: AttributedString(), count: grid.alignments.count))
                    if header { grid.headerRows += 1 }
                }
                let last = grid.rows.count - 1
                while grid.rows[last].count <= column { grid.rows[last].append(AttributedString()) }
                grid.rows[last][column] += block.text
                blocks[blocks.count - 1].table = grid
                continue
            }
            if let ordinal { block.marker = ordered == true ? "\(ordinal)." : "•" }
            blocks.append(block)
        }
        return blocks
    }

    /// Turns the `<br>` stand-ins back into real line breaks.
    private static func breakingLines(_ text: AttributedString) -> AttributedString {
        var text = text
        while let range = text.range(of: MarkdownHTML.lineBreak) { text.replaceSubrange(range, with: AttributedString("\n")) }
        return text
    }
}

/// Parsed content: plain Markdown blocks, or a `<details>` section holding more content.
indirect enum MarkdownContent: Identifiable {
    case blocks(id: Int, [MarkdownBlock])
    case details(id: Int, summary: AttributedString, open: Bool, body: [MarkdownContent])

    var id: Int {
        switch self {
        case .blocks(let id, _), .details(let id, _, _, _): id
        }
    }

    static func parse(_ source: String, relativeTo url: URL?) -> [Self] {
        var next = 0
        func build(_ segments: [MarkdownHTML.Segment]) -> [Self] {
            segments.map { segment in
                next += 1
                switch segment {
                case .markdown(let text):
                    return .blocks(id: next, MarkdownBlock.parse(text, relativeTo: url))
                case .details(let summary, let open, let body):
                    let id = next
                    let title = (try? AttributedString(markdown: summary, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                        ?? AttributedString(summary)
                    return .details(id: id, summary: title, open: open, body: build(body))
                }
            }
        }
        return build(MarkdownHTML.segments(source))
    }
}

struct MarkdownBody: View {
    let source: String
    let url: URL
    @State private var content: [MarkdownContent] = []

    var body: some View {
        MarkdownContentView(content: content)
            .textSelection(.enabled)
            .task(id: source) {
                let parsed = await Task.detached(priority: .userInitiated) { MarkdownContent.parse(source, relativeTo: url) }.value
                if !Task.isCancelled { content = parsed }
            }
    }
}

private struct MarkdownContentView: View {
    let content: [MarkdownContent]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(content) { part in
                switch part {
                case .blocks(_, let blocks):
                    ForEach(blocks) { MarkdownBlockView(block: $0) }
                case .details(_, let summary, let open, let body):
                    AnyView(MarkdownDetails(summary: summary, initiallyOpen: open, content: body))
                }
            }
        }
    }
}

/// A collapsible `<details>` section, closed unless the author marked it `open`.
private struct MarkdownDetails: View {
    let summary: AttributedString
    let initiallyOpen: Bool
    let content: [MarkdownContent]
    @State private var expanded: Bool?

    var body: some View {
        let open = expanded ?? initiallyOpen
        VStack(alignment: .leading, spacing: 10) {
            Button { expanded = !open } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Ink.faint)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(summary).font(.system(size: 14, weight: .medium)).foregroundStyle(Ink.text)
                        .multilineTextAlignment(.leading)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                MarkdownContentView(content: content).padding(.leading, 17)
            }
        }
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock

    private var font: Font {
        if block.code { return .system(size: 12.5, design: .monospaced) }
        switch block.heading {
        case 0: return .system(size: 14, weight: .regular)
        case 1: return .system(size: 17, weight: .semibold)
        case 2: return .system(size: 15, weight: .semibold)
        case 3: return .system(size: 14, weight: .semibold)
        default: return .system(size: 13.5, weight: .semibold)
        }
    }

    var body: some View {
        if let table = block.table {
            MarkdownTableView(table: table).padding(.top, 2)
        } else {
            let codeShape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let marker = block.marker { Text(marker).foregroundStyle(Ink.faint) }
                Text(block.text)
                    .font(font)
                    .foregroundStyle(block.heading == 0 ? Ink.prose : Ink.text)
                    .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(block.code ? 12 : 0)
            .background(block.code ? Ink.surface : .clear, in: codeShape)
            .overlay {
                if block.code { codeShape.strokeBorder(Color.white.opacity(0.09)) }
            }
            .padding(.leading, block.quoted ? 12 : CGFloat(block.listDepth) * 8)
            .overlay(alignment: .leading) {
                if block.quoted {
                    RoundedRectangle(cornerRadius: 1.5).fill(Ink.blue.opacity(0.45)).frame(width: 2.5)
                }
            }
            .padding(.top, block.heading > 0 && block.id > 0 ? 8 : 0)
        }
    }
}

/// A bordered grid with a header row, like GitHub's tables. Cells wrap instead of scrolling.
private struct MarkdownTableView: View {
    let table: MarkdownTable

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                let header = index < table.headerRows
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                        let alignment = table.alignments.indices.contains(column) ? table.alignments[column] : .leading
                        Text(cell)
                            .font(.system(size: 13, weight: header ? .semibold : .regular))
                            .foregroundStyle(header ? Ink.text : Ink.prose)
                            .multilineTextAlignment(alignment == .trailing ? .trailing : (alignment == .center ? .center : .leading))
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
                            .background(header ? Color.white.opacity(0.045) : (index % 2 == 0 ? Color.white.opacity(0.018) : .clear))
                            .overlay(alignment: .leading) {
                                if column > 0 { Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1) }
                            }
                    }
                }
                if index < table.rows.count - 1 {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.1)) }
    }
}
