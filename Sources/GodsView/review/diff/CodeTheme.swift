import AppKit

/// Colors and metrics for reading code, shared by the virtualized diff and the file viewer.
/// The dark palette and type metrics from T3 Code’s unified PR diff at 100% zoom.
enum CodeTheme {
    static let defaultFontSize: CGFloat = 13
    static let minFontSize: CGFloat = 11
    static let maxFontSize: CGFloat = 15

    static func clampFontSize(_ value: Double) -> CGFloat {
        min(maxFontSize, max(minFontSize, CGFloat(value.rounded())))
    }

    static func font(size: CGFloat = defaultFontSize) -> NSFont {
        NSFont(name: "Menlo-Regular", size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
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

    static let background = color(0x000000)
    static let text = color(0xFAFAFA)
    static let gutterText = color(0x9B9B9B)
    static let additionNumber = color(0x07C480)
    static let deletionNumber = color(0xFF2E3F)
    static let additionFill = color(0x02100B)
    static let deletionFill = color(0x170705)
    static let additionGutter = color(0x04100B)
    static let deletionGutter = color(0x170806)
    static let deletionStripe = color(0x331512)
    static let additionWord = color(0x083423)
    static let deletionWord = color(0x461011)

    static let textSelection = color(0x325070)
    static let lineSelection = color(0x070D15)
    static let gutterSelection = color(0x080E15)
    static let selectedNumber = color(0x73B6FF)
    static let selectionEdge = color(0x009FFF)
    static let commentSurface = color(0x10161D)
    static let reviewAccent = color(0x2F66EF)

    static let separatorFill = color(0x070707)
    static let separatorText = color(0x7A7A7A)
    static let headerRule = color(0x0C0C0C)
    static let headerText = color(0xF5F5F5)
    static let mutedText = color(0xA1A1A1)
    static let additionStat = color(0x00D492)
    static let deletionStat = color(0xFB414A)
    static let treeModified = color(0x08C0EF)
    static let treeAdded = additionNumber
    static let treeRemoved = deletionNumber
    static let treeRenamed = color(0xFFCA00)

    /// File names in the tree, file headers and toolbars.
    static let fileLabelSize: CGFloat = 14
    /// Buttons, counts and notes beside file names.
    static let fileActionSize: CGFloat = 13
    static var separatorFont: NSFont { .systemFont(ofSize: 11) }
    static let fileHeaderHeight: CGFloat = 38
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
