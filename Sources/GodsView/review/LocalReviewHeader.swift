import AppKit
import SwiftUI
import GitHubCore

/// What is compared with what, for work in a folder on this Mac.
struct LocalReviewHeader: View {
    let local: LocalDiff
    let store: Workspace
    private var review: ReviewSession { store.review }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { store.chooseShownBranch() } label: {
                    HStack(spacing: 6) {
                        Text(local.branch).font(.system(size: 17, weight: .medium)).foregroundStyle(Ink.text)
                            .lineLimit(1).truncationMode(.middle)
                        DiffIcon.down.label(size: 14).foregroundStyle(Ink.dim)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("\(local.branch)\nClick to show another branch")
                .accessibilityLabel("Showing \(local.branch). Choose another branch")
                Spacer(minLength: 8)
                if store.local.refreshing { ProgressView().controlSize(.small) }
                Button { Task { await store.local.refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .buttonStyle(ReviewButtonStyle(tone: .secondary)).disabled(store.local.refreshing).fixedSize()
                    .help("Read the files again. GodsView also does this when you come back to it.")
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: local.folder)) } label: { Label("Open folder", systemImage: "folder") }
                    .buttonStyle(ReviewButtonStyle(tone: .secondary)).fixedSize().help(local.folder)
            }.frame(height: 24)
            HStack(spacing: 8) {
                Text("Compared with").foregroundStyle(Ink.dim).fixedSize()
                Button { store.chooseCompareBranch() } label: {
                    HStack(spacing: 6) {
                        DiffIcon.commit.label(size: 14)
                        Text(local.baseTitle).lineLimit(1).truncationMode(.middle)
                        DiffIcon.down.label(size: 12)
                    }
                }
                .buttonStyle(ReviewButtonStyle(tone: .secondary))
                .help("Choose the branch to compare with (⇧⌘K)")
                .accessibilityLabel("Compared with \(local.baseTitle). Choose another branch")
                Text(contents).foregroundStyle(Ink.dim).lineLimit(1).layoutPriority(-1)
                Spacer(minLength: 0)
            }.frame(height: 24)
            if let problem = store.local.problem {
                Label("Couldn’t refresh. Showing the last version. " + problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Ink.amber).lineLimit(2).textSelection(.enabled)
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Ink.detail)
        .overlay(alignment: .bottom) { Color(nsColor: CodeTheme.headerRule).frame(height: 1) }
    }

    private var contents: String {
        guard !review.commitsLoading else { return "" }
        let count = review.commits.count
        if local.head != nil { return "\(count) \(count == 1 ? "commit" : "commits")" }
        return count == 0 ? "Uncommitted changes only" : "\(count) \(count == 1 ? "commit" : "commits") and uncommitted changes"
    }
}
