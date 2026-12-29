import AppKit
import SwiftUI

/// The right-hand column for references. It shares T3's place and width: only one is open.
struct ReferencesColumn: View {
    let store: Workspace
    let review: ReviewSession

    var body: some View {
        let visible = review.referencesOpen && !store.focusingFile
        let width = store.t3Width
        Group {
            if let search = review.references { ReferencesPanel(search: search, review: review) } else { Color.clear }
        }
        .frame(width: width).frame(maxHeight: .infinity)
        .background(Ink.rail)
        .overlay(alignment: .leading) { RightPanelEdge(store: store, label: "References panel width") }
        .frame(width: visible ? width : 0, alignment: .leading)
        .clipped().allowsHitTesting(visible).accessibilityHidden(!visible)
        .transaction { $0.animation = nil }
    }
}

/// The draggable left edge of a right-hand panel (T3 or references).
struct RightPanelEdge: View {
    let store: Workspace
    let label: String
    @State private var dragStart: CGFloat?

    var body: some View {
        Color.clear.frame(width: 8)
            .overlay(alignment: .leading) { WorkspaceRule(vertical: true) }
            .contentShape(Rectangle())
            .onHover { over in if over { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { drag in
                    let start = dragStart ?? store.t3Width
                    dragStart = start
                    store.resizeT3(to: start - drag.translation.width)
                }
                .onEnded { _ in dragStart = nil })
            .accessibilityElement().accessibilityLabel(label)
            .accessibilityValue("\(Int(store.t3Width)) points")
            .accessibilityAdjustableAction { change in
                store.resizeT3(to: store.t3Width + (change == .increment ? 20 : -20))
            }
    }
}

/// Where a name is defined and used across the repository, grouped by file, like GitHub's
/// symbols panel. Files changed in this pull request open in the diff; others open on GitHub.
struct ReferencesPanel: View {
    let search: ReferenceSearch
    let review: ReviewSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            WorkspaceRule()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("References").font(.system(size: 13, weight: .medium))
                Spacer(minLength: 4)
                Button { review.referencesVisible = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(IconButtonStyle()).help("Close references").accessibilityLabel("Close references")
            }
            Text(search.name).font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(Ink.text).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Text(search.folder == nil ? "\(search.title) at \(String(search.commit.prefix(7)))" : search.title)
                .font(.system(size: 11)).foregroundStyle(Ink.faint).lineLimit(1).truncationMode(.middle)
        }.padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ViewBuilder private var content: some View {
        switch search.phase {
        case .downloading:
            status(search.folder == nil ? "Downloading \(search.title)…" : "Reading \(search.title)…",
                   detail: search.folder != nil ? nil : "The first search in a pull request downloads the repository once. Later searches are instant.")
        case .searching:
            status("Searching for \(search.name)…", detail: nil)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 10) {
                Text("Couldn’t search the repository").font(.system(size: 12.5, weight: .medium))
                Text(message).font(.system(size: 11.5)).foregroundStyle(Ink.dim).textSelection(.enabled)
                Button("Try again") { search.retry() }
                    .buttonStyle(ActionButtonStyle(kind: .secondary, height: ControlSize.small))
            }.padding(14)
        case .done(let results):
            if results.count == 0 {
                Text("No uses of \(search.name) in this repository.")
                    .font(.system(size: 12)).foregroundStyle(Ink.dim).padding(14)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        section("Definitions", results.definitions)
                        section("References", results.references)
                        if results.truncated {
                            Text("Showing the first \(ReferenceScanner.limit) matches.")
                                .font(.system(size: 11)).foregroundStyle(Ink.faint).padding(14)
                        }
                    }.padding(.bottom, 12)
                }
            }
        }
    }

    private func status(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(title).font(.system(size: 12)).foregroundStyle(Ink.dim).lineLimit(2)
            }
            if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(Ink.faint) }
        }.padding(14)
    }

    @ViewBuilder private func section(_ title: String, _ matches: [ReferenceMatch]) -> some View {
        if !matches.isEmpty {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.dim)
                Text("\(matches.count)").font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(Ink.faint)
            }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
            ForEach(groups(matches), id: \.path) { group in
                fileRow(group.path)
                ForEach(group.matches) { match in matchRow(match) }
            }
        }
    }

    private func groups(_ matches: [ReferenceMatch]) -> [(path: String, matches: [ReferenceMatch])] {
        var result: [(path: String, matches: [ReferenceMatch])] = []
        for match in matches {
            if result.last?.path == match.path { result[result.count - 1].matches.append(match) }
            else { result.append((match.path, [match])) }
        }
        return result
    }

    private func inPullRequest(_ path: String) -> Bool { review.snapshot?.indices[path] != nil }

    private func fileRow(_ path: String) -> some View {
        let slash = path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
        return HStack(spacing: 6) {
            Image(systemName: "doc.text").font(.system(size: 10.5)).foregroundStyle(Ink.faint)
            (Text(path[..<slash]).foregroundStyle(Ink.faint) + Text(path[slash...]).foregroundStyle(Ink.prose))
                .font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 4)
            if inPullRequest(path) {
                Text(search.folder == nil ? "In this PR" : "Changed").font(.system(size: 9.5, weight: .medium)).foregroundStyle(Ink.blue)
                    .padding(.horizontal, 5).frame(height: 16)
                    .background(Ink.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 3)
        .help(path)
    }

    private func matchRow(_ match: ReferenceMatch) -> some View {
        Button { open(match) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(match.line)").font(.system(size: 11, design: .monospaced)).foregroundStyle(Ink.faint)
                    .frame(minWidth: 34, alignment: .trailing)
                Text(highlighted(match.text)).font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 3).contentShape(Rectangle())
        }
        .buttonStyle(ReferenceRowStyle())
        .padding(.horizontal, 4)
        .help(inPullRequest(match.path) ? "Show \(match.path) in the diff" : "Open \(match.path):\(match.line)" + (search.folder == nil ? " on GitHub" : ""))
        .accessibilityLabel("\(match.path), line \(match.line): \(match.text)")
    }

    /// The line with each whole-word use of the name picked out.
    private func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        result.foregroundColor = Ink.dim
        let source = text as NSString
        let needle = search.name
        var location = 0
        while location < source.length {
            let found = source.range(of: needle, options: .literal, range: NSRange(location: location, length: source.length - location))
            guard found.location != NSNotFound else { break }
            location = NSMaxRange(found)
            func word(_ index: Int) -> Bool {
                guard index >= 0, index < source.length else { return false }
                let c = source.character(at: index)
                return (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 36
            }
            guard !word(found.location - 1), !word(NSMaxRange(found)),
                  let range = Range(found, in: text), let start = AttributedString.Index(range.lowerBound, within: result),
                  let end = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[start..<end].foregroundColor = Ink.text
            result[start..<end].backgroundColor = Ink.amber.opacity(0.22)
        }
        return result
    }

    private func open(_ match: ReferenceMatch) {
        if inPullRequest(match.path) {
            review.singleFile = false
            review.mode = .diff
            review.reveal(match.path)
        } else if let url = search.url(for: match) {
            NSWorkspace.shared.open(url)
        }
    }
}

private struct ReferenceRowStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white.opacity(configuration.isPressed ? 0.09 : (hovered ? 0.05 : 0))))
            .onHover { hovered = $0 }
    }
}
