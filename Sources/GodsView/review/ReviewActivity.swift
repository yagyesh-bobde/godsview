import SwiftUI
import GitHubCore

struct ReviewChecksList: View {
    let checks: [PullRequestCheck]?
    let error: String?
    let retry: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionToggle(title: "Checks", expanded: $expanded)
            if expanded {
                if let error { activityError(error, retry: retry) }
                if let checks {
                    if checks.isEmpty { Text("No checks reported").foregroundStyle(Ink.dim) }
                    ForEach(checks.indices, id: \.self) { index in
                        let check = checks[index]
                        HStack(spacing: 8) {
                            Image(systemName: check.passed ? "checkmark.circle" : check.failed ? "xmark.circle" : "circle.dashed")
                                .foregroundStyle(check.passed ? Ink.green : check.failed ? Ink.red : Ink.dim)
                            if let url = check.url { Link(check.title, destination: url) }
                            else { Text(check.title) }
                            Spacer()
                            Text(check.result.replacingOccurrences(of: "_", with: " ").capitalized).foregroundStyle(Ink.dim)
                        }.padding(.vertical, 4)
                        Color(nsColor: CodeTheme.headerRule).frame(height: 1)
                    }
                } else if error == nil {
                    ProgressView().controlSize(.small)
                }
            }
        }.font(.system(size: 12))
    }
}

struct ReviewConversation: View {
    let item: InboxItem
    let comments: [DiscussionComment]?
    let error: String?
    let store: Workspace
    let retry: () -> Void
    @State private var expanded = true
    @State private var newestFirst = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionToggle(title: comments.map { "Comments (\($0.count))" } ?? "Comments", expanded: $expanded)
                Spacer()
                if let comments, comments.count > 1 {
                    Button { newestFirst.toggle() } label: {
                        Label(newestFirst ? "Newest first" : "Oldest first", systemImage: "arrow.up.arrow.down")
                    }.buttonStyle(ReviewButtonStyle())
                }
                Button { store.review.sheet = .comment } label: {
                    DiffIcon.message.label()
                }.buttonStyle(ReviewButtonStyle()).accessibilityLabel("Comment on pull request")
            }
            if expanded {
                if let error { activityError(error, retry: retry) }
                if let comments {
                    if comments.isEmpty { Text("No conversation comments").font(.system(size: 12)).foregroundStyle(Ink.dim) }
                    ForEach(newestFirst ? Array(comments.reversed()) : comments) { comment in
                        ReviewCommentCard(item: item, comment: comment)
                    }
                    if comments.count == 20 { Link("View full conversation on GitHub", destination: item.pr.url) }
                } else if error == nil {
                    ProgressView().controlSize(.small)
                }
            }
        }
    }
}

private struct SectionToggle: View {
    let title: String
    @Binding var expanded: Bool

    var body: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 6) {
                Text(title)
                (expanded ? DiffIcon.down : .right).label(size: 12)
            }
        }.buttonStyle(ReviewButtonStyle()).accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
}

private struct ReviewCommentCard: View {
    let item: InboxItem
    let comment: DiscussionComment

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                if let author = comment.author { ReviewAvatar(author: author, size: 18) }
                Text(comment.author?.login ?? "Deleted user").fontWeight(.medium)
                Text(relative(comment.createdAt)).foregroundStyle(Ink.dim)
                Spacer()
            }.font(.system(size: 12)).padding(10)
            Color(nsColor: CodeTheme.headerRule).frame(height: 1)
            MarkdownBody(source: comment.body ?? comment.bodyText, url: item.pr.url).padding(10)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.015), in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.06)) }
    }
}

struct ReviewTimeline: View {
    let item: InboxItem
    let commits: [ReviewCommit]
    let comments: [DiscussionComment]
    let newestFirst: Bool
    let select: (ReviewCommit) -> Void
    @State private var commentsExpanded = false

    private var oldestFirst: [ReviewCommit] { commits.sorted { ($0.committedDate ?? .distantPast) < ($1.committedDate ?? .distantPast) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !comments.isEmpty, newestFirst { commentGroup }
            opened
            ForEach(newestFirst ? Array(oldestFirst.reversed()) : oldestFirst) { commit in
                Button { select(commit) } label: {
                    event(icon: "point.topleft.down.to.point.bottomright.curvepath", title: commit.messageHeadline,
                          detail: commit.shortID + (commit.committedDate.map { "  " + relative($0) } ?? ""),
                          author: commit.author?.user) {
                        if let added = commit.additions, let removed = commit.deletions {
                            DiffStat(additions: added, deletions: removed)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("View this commit’s diff").accessibilityLabel(commit.messageHeadline)
            }
            if !comments.isEmpty, !newestFirst { commentGroup }
        }
        .background(alignment: .leading) {
            Rectangle().fill(.white.opacity(0.07)).frame(width: 1).padding(.leading, 13).padding(.vertical, 10)
        }
    }

    private var opened: some View {
        event(icon: "arrow.triangle.pull", title: (item.pr.author?.login ?? "Author") + " opened this pull request",
              detail: item.pr.createdAt.map(relative) ?? "") { EmptyView() }
    }

    private var commentGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { commentsExpanded.toggle() } label: {
                event(icon: "bubble.left.and.bubble.right", title: "\(comments.count) \(comments.count == 1 ? "comment" : "comments")",
                      detail: "") { (commentsExpanded ? DiffIcon.down : .right).label(size: 12) }
            }.buttonStyle(.plain)
            if commentsExpanded {
                ForEach(newestFirst ? Array(comments.reversed()) : comments) { comment in
                    ReviewCommentCard(item: item, comment: comment)
                }.padding(.leading, 40)
            }
        }
    }

    private func event<Trailing: View>(icon: String, title: String, detail: String, author: PullRequest.Author? = nil,
                                       @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 14) {
            Group {
                if let author { ReviewAvatar(author: author, size: 26) }
                else if icon == "arrow.triangle.pull" { DiffIcon.pullRequest.label(size: 14) }
                else { Image(systemName: icon).font(.system(size: 11)) }
            }.foregroundStyle(Ink.dim).frame(width: 26, height: 26).background(.black, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Ink.text).lineLimit(2)
                if !detail.isEmpty { Text(detail).font(.system(size: 11)).foregroundStyle(Ink.dim) }
            }
            Spacer(minLength: 8)
            trailing()
        }.frame(minHeight: 45)
    }
}

private func activityError(_ error: String, retry: @escaping () -> Void) -> some View {
    HStack {
        Text(error).lineLimit(1).help(error).foregroundStyle(Ink.dim)
        Button("Retry", action: retry).buttonStyle(ReviewButtonStyle())
    }.font(.system(size: 12))
}
