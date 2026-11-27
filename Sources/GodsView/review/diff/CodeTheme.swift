import AppKit
import SwiftUI

/// Colors and metrics for reading code, shared by the virtualized diff and the file viewer.
///
/// Matched to T3 Code's diff surface (its `@pierre/diffs` dark theme), measured from a
/// side-by-side screenshot: SF Mono 12 in 20-point rows on a pure black surface, one
/// line-number column colored by the change, no +/− column, row tints that mix about 9%
/// emerald-500 / red-500 into black, and changed words at about 30%.
enum CodeTheme {
    static let defaultFontSize: CGFloat = 12
    static let minFontSize: CGFloat = 11
    static let maxFontSize: CGFloat = 15

    static func clampFontSize(_ value: Double) -> CGFloat {
        min(maxFontSize, max(minFontSize, CGFloat(value.rounded())))
    }

    static func font(size: CGFloat = defaultFontSize) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }
    static var font: NSFont { font(size: defaultFontSize) }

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
    static let advance: CGFloat = advance(for: defaultFontSize)

    private static func mix(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ amount: CGFloat) -> NSColor {
        NSColor(srgbRed: red / 255 * amount, green: green / 255 * amount, blue: blue / 255 * amount, alpha: 1)
    }

    /// T3's code surface is pure black.
    static let background = NSColor.black
    static let text = NSColor(white: 0.9, alpha: 1)

    /// Line numbers on unchanged rows (≥ 4.5:1 on black); changed rows use the change color.
    static let gutterText = NSColor(white: 0.47, alpha: 1)
    /// emerald-500 and red-500, the colors of changed line numbers and edge bars.
    static let additionNumber = NSColor(srgbRed: 16 / 255, green: 185 / 255, blue: 129 / 255, alpha: 1)
    static let deletionNumber = NSColor(srgbRed: 239 / 255, green: 68 / 255, blue: 68 / 255, alpha: 1)
    static let additionEdge = additionNumber
    static let deletionEdge = deletionNumber
    /// Row tints: 9% of the change color over black.
    static let additionFill = mix(16, 185, 129, 0.09)
    static let deletionFill = mix(239, 68, 68, 0.09)
    /// Changed words inside a paired line: 30% of the change color over black.
    static let additionWord = mix(16, 185, 129, 0.3)
    static let deletionWord = mix(239, 68, 68, 0.3)

    /// The quiet bar that stands for unchanged lines left out between hunks.
    static let separatorFill = NSColor(white: 1, alpha: 0.035)
    static let separatorText = NSColor(white: 0.5, alpha: 1)
    /// File headers sit on the code surface, separated by a hairline.
    static let headerRule = NSColor(white: 1, alpha: 0.08)

    /// File names in the changed files tree take their change color, as in T3 Code.
    static let treeModified = NSColor(srgbRed: 0.27, green: 0.68, blue: 0.88, alpha: 1)
    static let treeAdded = NSColor(srgbRed: 0.18, green: 0.76, blue: 0.62, alpha: 1)
    static let treeRemoved = NSColor(srgbRed: 0.96, green: 0.45, blue: 0.45, alpha: 1)
    static let treeRenamed = NSColor(srgbRed: 0.95, green: 0.72, blue: 0.36, alpha: 1)

    /// Height of the sticky file header rows, and of the space between files.
    static let fileHeaderHeight: CGFloat = 30
    static let fileGapHeight: CGFloat = 14
    /// Height of a separator row between hunks.
    static func separatorHeight(fontSize: CGFloat = defaultFontSize) -> CGFloat { lineHeight(for: fontSize) + 4 }

    /// Width of the change bar on the left edge.
    static let edge: CGFloat = 2
    /// Left padding before the line number.
    static let inset: CGFloat = 10
    /// Minimum digits for the single line-number column. Each diff sizes the column from its
    /// largest line number, so code, background and hit targets stay aligned past 9,999.
    static let numberColumns = 4
    static func digits(for largest: Int) -> Int { max(numberColumns, String(max(largest, 0)).count) }
    /// The number column and a gap before the code (the gap also holds the comment button).
    static func gutterColumns(_ digits: Int) -> Int { digits + 3 }
    static func gutterWidth(_ digits: Int, fontSize: CGFloat = defaultFontSize) -> CGFloat {
        inset + (CGFloat(digits) + 2.5) * advance(for: fontSize)
    }

    /// Space kept clear after wrapped code at the right edge of the diff.
    static let wrapPadding: CGFloat = 14
    /// Where code starts in a diff row: after the inset and the number column.
    static func codeStart(_ digits: Int, fontSize: CGFloat = defaultFontSize) -> CGFloat {
        inset + CGFloat(gutterColumns(digits)) * advance(for: fontSize)
    }
    /// How wide code may be before it wraps, in a diff row `rowWidth` points wide.
    static func wrapWidth(rowWidth: CGFloat, digits: Int, fontSize: CGFloat = defaultFontSize) -> CGFloat {
        max(advance(for: fontSize) * 8, rowWidth - codeStart(digits, fontSize: fontSize) - wrapPadding).rounded(.down)
    }
    /// A diff code row: one line height for each screen line its code wraps onto.
    static func diffRowHeight(lines: Int, fontSize: CGFloat = defaultFontSize) -> CGFloat {
        CGFloat(max(1, lines)) * lineHeight(for: fontSize)
    }

    /// Line height shared by diff rows and the TextKit file viewer: T3's 20 points at 12pt.
    static func lineHeight(for fontSize: CGFloat = defaultFontSize) -> CGFloat {
        max(20, ceil(fontSize * 1.54))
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
