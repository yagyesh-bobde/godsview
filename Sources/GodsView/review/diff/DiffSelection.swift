import AppKit
import SwiftUI
import GitHubCore

struct DiffTextPosition: Comparable {
    let row: Int
    let offset: Int

    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.row, lhs.offset) < (rhs.row, rhs.offset) }
}

struct DiffTextSelection: Equatable {
    let anchor: DiffTextPosition
    let head: DiffTextPosition

    var rows: ClosedRange<Int> { min(anchor.row, head.row)...max(anchor.row, head.row) }
    var isEmpty: Bool { anchor == head }

    func range(in row: Int, length: Int) -> NSRange? {
        guard !isEmpty, rows.contains(row) else { return nil }
        let first = min(anchor, head), last = max(anchor, head)
        let lower = row == first.row ? min(first.offset, length) : 0
        let upper = row == last.row ? min(last.offset, length) : length
        return NSRange(location: lower, length: upper - lower)
    }

    func copy(using textForRow: (Int) -> String?) -> String {
        rows.compactMap { row -> String? in
            guard let code = textForRow(row) else { return nil }
            let text = code as NSString
            guard let range = range(in: row, length: text.length) else { return nil }
            if range.length == 0 { return "" }
            return text.substring(with: text.rangeOfComposedCharacterSequences(for: range))
        }.joined(separator: "\n")
    }
}

@MainActor @Observable
final class InlineReviewDraft {
    let target: FileCommentTarget
    var text = ""
    var posting = false
    var error: String?

    init(target: FileCommentTarget) { self.target = target }
}

struct InlineReviewComposer: View {
    static let height: CGFloat = 122
    @Bindable var draft: InlineReviewDraft
    let item: InboxItem
    let client: GitHubClient
    let dismiss: () -> Void
    let ask: ((String) -> Void)?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let shape = RoundedRectangle(cornerRadius: 6)
            TextEditor(text: $draft.text)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: 66)
                .background(Color(nsColor: CodeTheme.commentSurface), in: shape)
                .overlay(alignment: .topLeading) {
                    if draft.text.isEmpty {
                        Text("Add a comment…").font(.system(size: 13)).foregroundStyle(Ink.dim)
                            .padding(.leading, 10).padding(.top, 8).allowsHitTesting(false)
                    }
                }
                .overlay(shape.strokeBorder(focused ? Color(nsColor: CodeTheme.reviewAccent) : .white.opacity(0.12)))
                .focused($focused)
                .accessibilityLabel("Comment on " + draft.target.description)
            HStack(spacing: 6) {
                if let error = draft.error {
                    Text(error).foregroundStyle(Ink.red).lineLimit(1).help(error)
                } else {
                    Text("⌘ Return to post").foregroundStyle(Ink.faint)
                }
                Spacer()
                Button("Cancel", action: dismiss)
                    .buttonStyle(ReviewButtonStyle())
                    .disabled(draft.posting)
                if let ask {
                    Button("Ask T3") { ask(draft.text) }
                        .buttonStyle(ReviewButtonStyle(tone: .secondary))
                        .disabled(draft.posting)
                }
                Button(draft.posting ? "Posting…" : "Post comment", action: submit)
                    .buttonStyle(ReviewButtonStyle(tone: .primary))
                    .disabled(draft.posting || draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
            }.font(.system(size: 11))
        }
        .padding(.top, 6).padding(.horizontal, 12)
        .frame(height: Self.height, alignment: .topLeading)
        .foregroundStyle(Ink.text)
        .onAppear { focused = true }
        .onExitCommand { if !draft.posting { dismiss() } }
    }

    private func submit() {
        guard !draft.posting else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft.posting = true
        draft.error = nil
        Task {
            defer { draft.posting = false }
            do {
                try await client.reviewComment(text, path: draft.target.path, commit: draft.target.commit,
                                               range: draft.target.range, on: item)
                dismiss()
            } catch {
                draft.error = error.localizedDescription
            }
        }
    }
}

extension NSString {
    func rangeOfWord(at offset: Int) -> NSRange? {
        guard length > 0 else { return nil }
        let offset = max(0, min(offset, length - 1))
        let character = rangeOfComposedCharacterSequence(at: offset)
        var word: NSRange?
        enumerateSubstrings(in: NSRange(location: 0, length: length), options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            if NSLocationInRange(offset, range) { word = range; stop.pointee = true }
        }
        return word ?? character
    }
}
