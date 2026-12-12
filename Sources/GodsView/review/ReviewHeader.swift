import AppKit
import SwiftUI
import GitHubCore

struct ReviewHeader: View {
    static let expandedHeight: CGFloat = 132
    static let compactHeight: CGFloat = 54
    let item: InboxItem
    let store: Workspace
    let compact: Bool
    private var pr: PullRequest { item.pr }
    private var review: ReviewSession { store.review }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            HStack(spacing: 5) {
                if !compact {
                    Text(pr.repository.nameWithOwner)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.dim)
                }
                Link(destination: pr.url) {
                    HStack(spacing: 2) {
                        Text("#\(pr.number)").fontWeight(.medium)
                        DiffIcon.externalLink.label(size: 10)
                    }.foregroundStyle(pr.stateColor)
                }.buttonStyle(.plain).fixedSize().help("Open pull request on GitHub")
                if compact { title }
                Spacer(minLength: 4)
                if !compact, let decision = pr.reviewDecision {
                    let label = decision == "APPROVED" ? "Approved" : decision == "CHANGES_REQUESTED" ? "Changes requested" : "Needs review"
                    Text(label).foregroundStyle(decision == "APPROVED" ? Ink.green : decision == "CHANGES_REQUESTED" ? Ink.red : Ink.amber)
                        .lineLimit(1).help(label)
                }
                if !pr.isOpen || pr.isDraft {
                    Text(pr.stateLabel).foregroundStyle(pr.stateColor).fixedSize()
                }
                if pr.isOpen && !pr.isDraft {
                    Button { review.sheet = .merge } label: {
                        Label { Text("Merge") } icon: { DiffIcon.merge.label(size: 14) }
                    }.buttonStyle(ReviewButtonStyle(tone: .primary))
                        .help("Review merge options")
                }
                Dropdown(width: 224, compact: true, showsChevron: false, options: actions) {
                    DiffIcon.more.label(size: 16).foregroundStyle(Ink.dim).frame(width: 20)
                }.accessibilityLabel("More pull request actions")
            }.frame(height: 24)
            if !compact { title }
            HStack(spacing: 8) {
                if let author = pr.author {
                    ReviewAvatar(author: author, size: 16)
                    if !compact {
                        Text(author.login).fontWeight(.medium).lineLimit(1).foregroundStyle(Ink.text)
                    }
                }
                TimelineView(.periodic(from: .now, by: 60)) { _ in
                    Text(relative(pr.updatedAt)).foregroundStyle(Ink.dim).lineLimit(1).fixedSize()
                        .help(pr.updatedAt.formatted(date: .abbreviated, time: .shortened))
                }
                if compact { branches }
                Spacer(minLength: 6)
                if compact { files }
                else {
                    CopyReviewValue("gh pr checkout \(pr.number)", help: "Copy checkout command")
                        .layoutPriority(-1)
                }
            }.frame(height: 20)
            if !compact {
                HStack {
                    branches
                    Spacer(minLength: 6)
                    files
                }.frame(height: 22)
            }
        }
        .font(.system(size: compact ? 11 : 12))
        .padding(.horizontal, 16)
        .padding(.vertical, compact ? 4 : 10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: compact ? Self.compactHeight : Self.expandedHeight, alignment: .center)
        .background(.black)
    }

    private var title: some View {
        Text(pr.title)
            .font(.system(size: compact ? 13 : 17, weight: .semibold))
            .foregroundStyle(Ink.text)
            .lineLimit(1)
            .truncationMode(.tail)
            .help(pr.title)
    }

    private var branches: some View {
        HStack(spacing: 4) {
            DiffIcon.layers.label(size: 12)
            CopyReviewValue(pr.baseRefName, help: "Copy base branch")
            DiffIcon.left.label(size: 12)
            CopyReviewValue(pr.headRefName, help: "Copy head branch")
        }.foregroundStyle(Ink.dim).layoutPriority(-1)
    }

    private var files: some View {
        Button { review.tab = .code; review.selectCommit(nil) } label: {
            HStack(spacing: 5) {
                DiffIcon.fileChanges.label(size: 14)
                Text("\(pr.changedFiles) \(pr.changedFiles == 1 ? "file" : "files")")
                DiffStat(additions: pr.additions, deletions: pr.deletions)
            }.foregroundStyle(Ink.dim)
        }.buttonStyle(ReviewButtonStyle()).fixedSize().help("Review all changed files")
    }

    private func actions() -> [DropdownOption] {
        var options = [
            DropdownOption("Open on GitHub", icon: "arrow.up.right.square") { NSWorkspace.shared.open(pr.url) },
            DropdownOption("Copy pull request link", icon: "link") { copyReviewValue(pr.url.absoluteString) },
            DropdownOption("Copy checkout command", icon: "terminal") { copyReviewValue("gh pr checkout \(pr.number)") },
            DropdownOption("Comment", icon: "text.bubble", presents: true) { review.sheet = .comment },
        ]
        if pr.isOpen {
            options.append(DropdownOption("Close pull request…", icon: "xmark.circle", presents: true) { review.sheet = .close })
        }
        return options
    }
}

struct CopyReviewValue: View {
    let value: String
    let hint: String
    @State private var copied = false

    init(_ value: String, help: String) { self.value = value; self.hint = help }

    var body: some View {
        Button {
            copyReviewValue(value)
            copied = true
        } label: {
            Text(value)
                .foregroundStyle(copied ? Color.clear : Ink.dim)
                .lineLimit(1).truncationMode(.middle)
                .overlay {
                    if copied { Text("Copied").foregroundStyle(Ink.text).lineLimit(1) }
                }
                .font(.custom("Menlo", size: 11))
                .padding(.horizontal, 3).padding(.vertical, 2)
                .background(.white.opacity(copied ? 0.04 : 0), in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(hint + " " + value)
        .accessibilityLabel(hint + ", " + value)
        .accessibilityValue(copied ? "Copied" : "")
        .task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(1.2)); copied = false } catch {}
        }
        .onChange(of: value) { copied = false }
    }
}

@MainActor func copyReviewValue(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
}

struct ReviewAvatar: View {
    let author: PullRequest.Author
    let size: CGFloat

    var body: some View {
        Group {
            if let url = author.avatarUrl {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: { Avatar(login: author.login, size: size) }
            } else {
                Avatar(login: author.login, size: size)
            }
        }.frame(width: size, height: size).clipShape(Circle()).accessibilityHidden(true)
    }
}

func relative(_ date: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .abbreviated
    return formatter.localizedString(for: date, relativeTo: .now)
}
