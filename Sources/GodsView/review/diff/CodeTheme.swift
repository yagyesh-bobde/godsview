import AppKit

/// Colors and metrics for reading code, shared by the virtualized diff and the file viewer.
/// Codex's dark palette: changed rows are its green and red at 12% over the panel, and changed
/// words at 30%.
enum CodeTheme {
    static let defaultFontSize: CGFloat = 13
    static let minFontSize: CGFloat = 11
    static let maxFontSize: CGFloat = 15

    static func clampFontSize(_ value: Double) -> CGFloat {
        min(maxFontSize, max(minFontSize, CGFloat(value.rounded())))
    }

    static func font(size: CGFloat = defaultFontSize) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static let advances: [CGFloat: CGFloat] = Dictionary(uniqueKeysWithValues:
        (Int(minFontSize)...Int(maxFontSize)).map { size in
            (CGFloat(size), measureAdvance(for: CGFloat(size)))
        }
    )

    /// Width of one monospaced column at the given point size.
    static func advance(for size: CGFloat = defaultFontSize) -> CGFloat {
        advances[size] ?? measureAdvance(for: size)
    }
    private static func measureAdvance(for size: CGFloat) -> CGFloat {
        ("0" as NSString).size(withAttributes: [.font: font(size: size)]).width
    }

    static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    static let background = color(0x181818)
    static let text = color(0xEDEDED)
    static let gutterText = color(0x8F8F8F)
    static let additionNumber = color(0x40C977)
    static let deletionNumber = color(0xFF6764)
    static let additionFill = color(0x1D2D23)
    static let deletionFill = color(0x331D1D)
    static let additionGutter = color(0x1D2D23)
    static let deletionGutter = color(0x331D1D)
    static let deletionStripe = color(0x5C2523)
    static let additionWord = color(0x244D35)
    static let deletionWord = color(0x5C2523)

    static let textSelection = color(0x1F4E7A)
    static let lineSelection = color(0x1B252F)
    static let gutterSelection = color(0x1B252F)
    static let selectedNumber = color(0x99CEFF)
    static let selectionEdge = color(0x339CFF)
    static let commentSurface = color(0x212121)
    static let reviewAccent = color(0x339CFF)

    static let separatorFill = color(0x1F1F1F)
    static let separatorText = color(0x8F8F8F)
    static let headerRule = color(0x2A2A2A)
    static let headerText = color(0xEDEDED)
    static let mutedText = color(0xAFAFAF)
    static let additionStat = color(0x40C977)
    static let deletionStat = color(0xFF6764)
    static let treeModified = color(0x339CFF)
    static let treeAdded = additionNumber
    static let treeRemoved = deletionNumber
    static let treeRenamed = color(0xFF8549)

    /// File names in the tree, file headers and toolbars.
    static let fileLabelSize: CGFloat = 13
    /// Buttons, counts and notes beside file names.
    static let fileActionSize: CGFloat = 12
    static var separatorFont: NSFont { .systemFont(ofSize: 11) }
    static let fileHeaderHeight: CGFloat = 40
    static let fileGapHeight: CGFloat = 14
    /// Height of a separator row between hunks.
    static func separatorHeight(fontSize: CGFloat = defaultFontSize) -> CGFloat { lineHeight(for: fontSize) + 4 }

    static let edge: CGFloat = 4
    static let numberColumns = 2

    static func digits(for largest: Int) -> Int { max(numberColumns, String(max(largest, 0)).count) }

    /// Two columns of left padding, one between the number and gutter edge, and one before code.
    static func inset(for fontSize: CGFloat) -> CGFloat { 2 + 2 * advance(for: fontSize) }
    static func gutterColumns(_ digits: Int) -> Int { digits + 2 }

    static func gutterWidth(_ digits: Int, fontSize: CGFloat = defaultFontSize) -> CGFloat {
        codeStart(digits, fontSize: fontSize) - advance(for: fontSize)
    }

    static func codeStart(_ digits: Int, fontSize: CGFloat = defaultFontSize) -> CGFloat {
        inset(for: fontSize) + CGFloat(gutterColumns(digits)) * advance(for: fontSize)
    }

    /// How wide code may be before it wraps, in a diff row `rowWidth` points wide.
    static func wrapWidth(rowWidth: CGFloat, digits: Int, fontSize: CGFloat = defaultFontSize) -> CGFloat {
        max(advance(for: fontSize) * 8, rowWidth - codeStart(digits, fontSize: fontSize) - advance(for: fontSize)).rounded(.down)
    }
    /// A diff code row: one line height for each screen line its code wraps onto.
    static func diffRowHeight(lines: Int, fontSize: CGFloat = defaultFontSize) -> CGFloat {
        CGFloat(max(1, lines)) * lineHeight(for: fontSize)
    }

    /// Line height shared by diff rows and the TextKit file viewer: T3's 20 points at 13 pt.
    static func lineHeight(for fontSize: CGFloat = defaultFontSize) -> CGFloat {
        max(20, (fontSize * 20 / defaultFontSize).rounded())
    }
    static func paragraph(for fontSize: CGFloat = defaultFontSize) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let height = lineHeight(for: fontSize)
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        return style
    }
    /// Centers monospaced glyphs inside the taller line box.
    static func baselineOffset(for fontSize: CGFloat = defaultFontSize) -> CGFloat {
        let activeFont = font(size: fontSize)
        return ((lineHeight(for: fontSize) - (activeFont.ascender - activeFont.descender)) / 2).rounded()
    }
}
