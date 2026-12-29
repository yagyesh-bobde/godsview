import SwiftUI
import GitHubCore

/// The dark palette, measured from the Codex desktop app. See DESIGN.md. Text and lines are
/// white at a set strength, so they hold up on every surface.
enum Ink {
    /// The window itself, behind the panel.
    static let ground = hex(0x0D0D0D)
    /// The panel people read in: headers, diffs, summaries.
    static let detail = hex(0x181818)
    /// Side columns inside the panel, one step down.
    static let rail = hex(0x131313)
    /// Menus, palettes and anything else that floats.
    static let floating = hex(0x212121)
    static let surface = Color.white.opacity(0.04)
    static let field = Color.white.opacity(0.05)
    static let selection = Color.white.opacity(0.08)
    static let line = Color.white.opacity(0.08)
    static let stroke = Color.white.opacity(0.08)
    static let text = hex(0xEDEDED)
    static let prose = hex(0xDFDFDF)
    static let dim = hex(0xAFAFAF)
    static let faint = hex(0x8F8F8F)
    /// The one accent: selection, links and focus. Main buttons are white instead.
    static let blue = hex(0x339CFF)
    static let red = hex(0xFF6764)
    static let green = hex(0x40C977)
    static let purple = hex(0xAD7BF9)
    static let amber = hex(0xFF8549)

    private static func hex(_ value: UInt32) -> Color { Color(nsColor: CodeTheme.color(value)) }
}

extension Queue {
    var symbol: String {
        switch self {
        case .inbox: "tray.2"
        case .reviews: "text.bubble"
        case .authored: "pencil.line"
        case .assigned: "person.crop.circle.badge.checkmark"
        case .saved: "bookmark"
        }
    }
}

struct SectionCaption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(Ink.faint)
    }
}

struct Avatar: View {
    let login: String
    var size: CGFloat = 22
    private var tint: Color {
        let colors = [Ink.blue, Ink.purple, Ink.green, Color.cyan, Color.pink]
        return colors[login.utf8.reduce(0) { ($0 + Int($1)) % colors.count }]
    }
    var body: some View {
        Text(String(login.prefix(1)).uppercased()).font(.system(size: size * 0.49, weight: .medium, design: .default))
            .frame(width: size, height: size).foregroundStyle(tint)
            .background(tint.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

struct StatePill: View {
    let text: String
    let color: Color
    var symbol: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .medium)) }
            Text(text)
        }.font(.system(size: 11, weight: .medium)).foregroundStyle(color)
            .padding(.horizontal, 8).frame(height: 22)
            .background {
                // One shape for fill and border, so the ends stay perfectly round.
                // A radius just under half the height: a full capsule path drew stray end
                // strokes in the 2× renders.
                RoundedRectangle(cornerRadius: 9.5, style: .circular)
                    .fill(color.opacity(0.13))
            }
    }
}

extension PullRequest {
    var stateColor: Color { state == "MERGED" ? Ink.purple : (isDraft || !isOpen ? Ink.dim : Ink.green) }
    var stateSymbol: String {
        if state == "MERGED" { return "arrow.triangle.merge" }
        if state == "CLOSED" { return "xmark" }
        return isDraft ? "pencil" : "arrow.triangle.pull"
    }
}
