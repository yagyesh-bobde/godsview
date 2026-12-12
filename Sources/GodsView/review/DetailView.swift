import SwiftUI
import GitHubCore

struct DetailView: View {
    let item: InboxItem
    let store: Workspace
    @State private var reload = 0
    @State private var posted = false
    @State private var comments: [DiscussionComment]?
    @State private var checks: [PullRequestCheck]?
    @State private var commentsError: String?
    @State private var checksError: String?
    @State private var retries = 0
    @State private var timelineNewestFirst = true
    @State private var compactActivityHeader = false

    private var pr: PullRequest { item.pr }
    let toggleFullScreen: () -> Void
    var review: ReviewSession { store.review }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabIndicator

    var body: some View {
        @Bindable var review = store.review
        VStack(alignment: .leading, spacing: 0) {
            if review.tab == .code || store.focusingFile {
                // In Code, the header sits over the diff column only and scrolls away with it,
                // while the file tree and T3 run the full height beside it and never move.
                CodeReviewView(item: item, store: store, toggleFullScreen: toggleFullScreen) {
                    if !store.focusingFile {
                        reviewChrome(scrolling: true)
                    }
                }
                .transition(.opacity)
            } else {
                reviewChrome(scrolling: false)
                ScrollView {
                    Group {
                        if review.tab == .summary { overview }
                        else {
                            ReviewTimeline(item: item, commits: review.commits, comments: comments ?? [],
                                           newestFirst: timelineNewestFirst) { commit in
                                review.tab = .code
                                review.selectCommit(commit.oid)
                            }
                            .frame(maxWidth: 790)
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .onGeometryChange(for: Bool.self) {
                        $0.frame(in: .named("review activity")).minY < -72
                    } action: { compactActivityHeader = $0 }
                }
                .coordinateSpace(name: "review activity")
                .id(review.tab)
                .onChange(of: review.tab) { compactActivityHeader = false }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(.opacity)
            }
        }
        // Keyed on state, so the toolbar button, ⌘ shortcuts and the diff scrolling past
        // its fold point all animate the same way. Focus mode is left out on purpose: the
        // window itself is changing size then, and it should not race a SwiftUI animation.
        .animation(Motion.layout(reduceMotion), value: review.headerCollapsed)
        .animation(Motion.swap(reduceMotion), value: review.tab)
        .background(Ink.detail)
        .task(id: "\(item.pr.diffRevision)/\(review.retry)") { await review.loadCommits(item, client: store.client) }
        .task(id: "\(item.pr.diffRevision)/\(review.commit ?? "all")/\(review.retry)") { await review.loadFiles(item, client: store.client) }
        .task(id: "\(item.id)/\(item.pr.updatedAt.timeIntervalSinceReferenceDate)/\(reload)/\(retries)") {
            if comments == nil { comments = await store.disk?.conversation(item.id) }
            async let loadedComments: () = loadComments()
            async let loadedChecks: () = loadChecks()
            _ = await (loadedComments, loadedChecks)
        }
        .sheet(item: $review.fileComment) { target in
            CommentSheet(item: item, client: store.client, target: target) { posted = true }
        }
        .sheet(item: $review.sheet) { sheet in
            switch sheet {
            case .comment:
                CommentSheet(item: item, client: store.client) {
                    if review.tab == .code { review.tab = .summary }
                    reload += 1
                    posted = true
                }
            case .close, .merge:
                PullRequestActionSheet(action: sheet == .merge ? .merge : .close, item: item, store: store)
            }
        }
        .overlay(alignment: .bottom) {
            if posted { Label("Comment posted", systemImage: "checkmark.circle.fill")
                .padding(8).background(.regularMaterial, in: Capsule()).padding()
                .task { try? await Task.sleep(for: .seconds(3)); posted = false } }
        }
    }

    private func reviewChrome(scrolling: Bool) -> some View {
        VStack(spacing: 0) {
            if review.headerCollapsed || (!scrolling && compactActivityHeader) {
                ReviewHeader(item: item, store: store, compact: true)
            } else {
                ReviewHeader(item: item, store: store, compact: false)
                    .overlay(alignment: .bottom) {
                        if scrolling {
                            CompactReviewOverlay(item: item, store: store)
                        }
                    }
            }
            tabBar
        }.background(.black)
    }

    private var tabBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(ReviewTab.allCases, id: \.self) { tab in
                    ReviewTabButton(tab: tab, count: tab == .code ? pr.changedFiles : nil, selected: review.tab == tab,
                                    indicator: tabIndicator) { review.tab = tab }
                        .fixedSize()
                }
            }
            .padding(2)
            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
            Spacer(minLength: 4)
            if review.tab == .summary, let checks, !checks.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: checks.allSatisfy(\.passed) ? "checkmark.circle" : "circle.dashed")
                        .foregroundStyle(checks.contains(where: \.failed) ? Ink.red : Ink.green)
                    Text("\(checks.filter(\.passed).count) of \(checks.count) passing")
                }.font(.system(size: 12)).foregroundStyle(Ink.dim)
            } else if review.tab == .discussion {
                let count = comments?.count ?? 0
                let commits = review.commits.count
                Text("\(count) \(count == 1 ? "comment" : "comments") · \(commits) \(commits == 1 ? "commit" : "commits")")
                    .font(.system(size: 11)).foregroundStyle(Ink.dim)
                Button {
                    timelineNewestFirst.toggle()
                } label: {
                    Label(timelineNewestFirst ? "Newest first" : "Oldest first", systemImage: "arrow.up.arrow.down")
                }.buttonStyle(ReviewButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .frame(height: WorkspaceHeaderRow.navigation.rawValue)
        .overlay(alignment: .bottom) { Color(nsColor: CodeTheme.headerRule).frame(height: 1) }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                let reviewers = pr.reviewRequests?.nodes.compactMap { $0.requestedReviewer?.login ?? $0.requestedReviewer?.name } ?? []
                if pr.reviewRequests != nil { summaryMetadata("Reviewers", icon: "person.2", values: reviewers) }
                summaryMetadata("Labels", icon: "tag", values: pr.labels.nodes.map(\.name))
            }
            PullRequestDescription(item: item, store: store)
            LinkedIssuesView(pr: pr)
            ReviewChecksList(checks: checks, error: checksError) { retries += 1 }
            ReviewConversation(item: item, comments: comments, error: commentsError, store: store) { retries += 1 }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryMetadata(_ title: String, icon: String, values: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label(title, systemImage: icon).foregroundStyle(Ink.dim).frame(width: 86, alignment: .leading)
            Text(values.isEmpty ? "None" : values.joined(separator: ", "))
                .foregroundStyle(values.isEmpty ? Ink.faint : Ink.prose)
        }.font(.system(size: 12))
    }

    private func loadComments() async {
        commentsError = nil
        do {
            let result = try await store.client.discussion(on: item)
            guard !Task.isCancelled else { return }
            comments = result
            await store.disk?.store(result, on: item.id)
        } catch {
            if !Task.isCancelled { commentsError = error.localizedDescription }
        }
    }

    private func loadChecks() async {
        checksError = nil
        do {
            let result = try await store.client.checks(on: item)
            guard !Task.isCancelled else { return }
            checks = result
        } catch {
            if !Task.isCancelled { checksError = error.localizedDescription }
        }
    }
}

private struct CompactReviewOverlay: View {
    let item: InboxItem
    let store: Workspace

    var body: some View {
        let scroll = store.review.headerScroll
        let distance = ReviewHeader.expandedHeight - ReviewHeader.compactHeight
        ReviewHeader(item: item, store: store, compact: true)
            .opacity(scroll >= distance - 3 ? 1 : 0)
            .allowsHitTesting(scroll >= distance - 3)
            .accessibilityHidden(scroll < distance - 3)
    }
}

/// The PR description, rendered like GitHub, with an editor that saves back to GitHub.
private struct PullRequestDescription: View {
    let item: InboxItem
    let store: Workspace
    /// The text just saved here, shown until GitHub's copy is refreshed.
    @State private var saved: String?
    @State private var draft: String?
    @State private var previewing = false
    @State private var isExpanded = true
    @State private var saving = false
    @State private var error: String?

    private var pr: PullRequest { item.pr }
    private var current: String { saved ?? pr.body ?? pr.bodyText }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button { isExpanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Text("Description")
                        (isExpanded ? DiffIcon.down : .right).label(size: 12)
                    }
                }.buttonStyle(ReviewButtonStyle())
                Spacer(minLength: 8)
                if draft == nil, isExpanded {
                    Button { draft = current; previewing = false; error = nil } label: { Label("Edit", systemImage: "pencil") }
                        .buttonStyle(ReviewButtonStyle())
                        .help("Edit the description on GitHub as \(item.account)")
                        .accessibilityLabel("Edit description")
                }
            }
            if isExpanded {
                if let draft {
                    editor(draft)
                } else if current.isEmpty {
                    Text("No description provided.").font(.callout).foregroundStyle(Ink.dim)
                } else {
                    MarkdownBody(source: current, url: pr.url)
                }
            }
        }
        .onChange(of: pr.updatedAt) { saved = nil }
    }

    @ViewBuilder private func editor(_ text: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Picker("", selection: $previewing) {
            Text("Write").tag(false)
            Text("Preview").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        Group {
            if previewing {
                ScrollView {
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Nothing to preview.").font(.callout).foregroundStyle(Ink.dim).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        MarkdownBody(source: text, url: pr.url).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(12)
            } else {
                TextEditor(text: Binding(get: { draft ?? "" }, set: { draft = $0 }))
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .disabled(saving)
                    .accessibilityLabel("Description in Markdown")
            }
        }
        .frame(minHeight: 260, maxHeight: 520)
        .background(Ink.surface, in: shape)
        .overlay { shape.strokeBorder(Color.white.opacity(0.1)) }
        HStack(spacing: 8) {
            Text("Markdown and GitHub’s HTML are supported. Saving updates the PR on GitHub as \(item.account).")
                .font(.system(size: 11.5)).foregroundStyle(Ink.faint).lineLimit(2)
            Spacer(minLength: 8)
            if saving { ProgressView().controlSize(.small) }
            Button("Cancel") { draft = nil; error = nil }
                .buttonStyle(ActionButtonStyle(kind: .ghost, height: ControlSize.small))
                .keyboardShortcut(.cancelAction).disabled(saving)
            Button("Save") { save(text) }
                .buttonStyle(ActionButtonStyle(kind: .primary(Ink.green), height: ControlSize.small))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(saving || text == current)
        }
        if let error {
            Text(error).font(.system(size: 12)).foregroundStyle(Ink.red).textSelection(.enabled)
        }
    }

    private func save(_ text: String) {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await store.client.updateDescription(text, on: item)
                saved = text
                draft = nil
                // Pick up GitHub's copy (and its new updated time) in the background.
                Task { await store.refresh() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct CommentSheet: View {
    let item: InboxItem
    let client: GitHubClient
    var target: FileCommentTarget? = nil
    let onPost: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var bodyText = ""
    @State private var posting = false
    @State private var error: String?

    var body: some View {
        let editorShape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a comment").font(.title2.bold())
            Text("\(item.pr.repository.nameWithOwner) #\(item.pr.number)").font(.caption.monospaced()).foregroundStyle(Ink.dim)
            if let target {
                Text(target.description).font(.callout.monospaced()).textSelection(.enabled)
                Text(String(target.commit.prefix(10))).font(.caption.monospaced()).foregroundStyle(Ink.dim)
            }
            TextEditor(text: $bodyText).font(.body).padding(8).scrollContentBackground(.hidden)
                .frame(height: 124).background(Ink.surface, in: editorShape)
                .overlay(editorShape.strokeBorder(Ink.stroke))
                .accessibilityLabel("Comment body")
            if let error { Text(error).foregroundStyle(Ink.red).font(.caption).textSelection(.enabled) }
            HStack {
                Avatar(login: item.account)
                Text(item.account).font(.caption)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(posting)
                    .buttonStyle(ActionButtonStyle(kind: .secondary, height: ControlSize.large))
                Button(posting ? "Posting…" : "Post comment") {
                    posting = true
                    error = nil
                    Task {
                        defer { posting = false }
                        do {
                            if let target {
                                try await client.reviewComment(bodyText, path: target.path, commit: target.commit,
                                                               range: target.range, on: item)
                            } else {
                                try await client.comment(bodyText, on: item)
                            }
                            onPost()
                            dismiss()
                        }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(posting || bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .buttonStyle(ReviewButtonStyle(tone: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }.padding(24).frame(width: 465).background(Ink.detail).preferredColorScheme(.dark).interactiveDismissDisabled(posting)
    }
}

/// A rounded tab. The selected background slides between tabs instead of blinking.
private struct ReviewTabButton: View {
    let tab: ReviewTab
    let count: Int?
    let selected: Bool
    let indicator: Namespace.ID
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        Button(action: action) {
            Text(tab == .discussion ? "Timeline" : tab.rawValue)
                .font(.system(size: CodeTheme.fileLabelSize, weight: .medium))
                .foregroundStyle(Color(nsColor: selected || hovered ? CodeTheme.headerText : CodeTheme.mutedText))
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background {
                    if selected {
                        shape.fill(Color.white.opacity(0.10)).matchedGeometryEffect(id: "selected tab", in: indicator)
                    } else if hovered {
                        shape.fill(Color.white.opacity(0.04))
                    }
                }
                .contentShape(shape)
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityLabel(count.map { "\(tab.rawValue), \($0) files" } ?? (tab == .discussion ? "Timeline" : tab.rawValue))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
