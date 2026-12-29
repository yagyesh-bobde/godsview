import AppKit
import SwiftUI
import GitHubCore

struct CodeReviewView<Header: View>: View {
    let item: InboxItem
    @Bindable var store: Workspace
    var review: ReviewSession { store.review }
    private var viewed: ViewedFiles { review.cache.viewed(on: item) }
    let toggleFullScreen: () -> Void
    /// The PR rows above the diff. They scroll away with the diff like a page header.
    @ViewBuilder let header: () -> Header
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Measured heights of the header and of everything drawn over the diff (header + controls).
    @AppStorage("reviewSplitDiff") private var split = false
    @AppStorage("reviewWrapDiff") private var wraps = true
    @AppStorage("reviewShowWhitespace") private var showsWhitespace = false
    @State private var headerHeight: CGFloat = 0
    @State private var chromeHeight: CGFloat = 0

    var body: some View {
        let stream = editorPhase == .stream
        ZStack(alignment: .top) {
            HStack(spacing: 0) {
                editorArea
                    .frame(minWidth: Workspace.minimumDiffWidth, maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, stream ? 0 : chromeHeight)
                WorkspacePane(store: store, visible: store.treeVisible, trailing: true, background: Ink.rail) {
                    FileTreeView(review: review, viewed: viewed, item: item, client: store.client,
                                 openSearch: { store.palette = .files }, width: store.sidebarWidth)
                }
                .modifier(DiffFileTreeInset(review: review, chrome: chromeHeight, scrolling: stream))
                T3Column(store: store, review: review, item: item)
                    .modifier(DiffFileTreeInset(review: review, chrome: chromeHeight, scrolling: stream))
                ReferencesColumn(store: store, review: review)
                    .modifier(DiffFileTreeInset(review: review, chrome: chromeHeight, scrolling: stream))
            }
            VStack(alignment: .leading, spacing: 0) {
                header()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                chrome
            }
            .background(Ink.detail)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chromeHeight = $0 }
            .modifier(ReviewHeaderScroll(review: review, enabled: stream))
        }
        .clipped()
        .task(id: item.pr.diffRevision) { await viewed.refresh(item, client: store.client) }
    }

    private var chrome: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            if let error = review.filesError, review.snapshot != nil {
                HStack {
                    Text("Refresh failed. Showing cached changes.").help(error)
                    Button("Retry") { review.retry += 1 }
                }.font(.caption).padding(6)
            }
            if let error = viewed.error {
                HStack {
                    Text("Viewed files: " + error).lineLimit(2)
                    Button("Refresh") { Task { await viewed.refresh(item, client: store.client) } }
                }.font(.caption).padding(6)
            }
        }
    }

    private var editorArea: some View {
            editor.frame(maxWidth: .infinity, maxHeight: .infinity)
                // Scrolling updates the selected path. Only animate changes to what the editor shows.
                .animation(Motion.swap(reduceMotion), value: editorPhase)
                .clipped()
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            commitControls.layoutPriority(-1)
            if !review.filesLoading {
                HStack(spacing: 8) {
                    Text(review.commit == nil && review.files.count < item.pr.changedFiles
                         ? "\(review.files.count) of \(item.pr.changedFiles) files" : "\(review.files.count) files")
                        .lineLimit(1)
                    if !viewed.files.isEmpty, review.commit == nil {
                        Text("\(review.files.count { viewed.files[$0.filename] == true }) / \(review.files.count) viewed")
                            .font(.system(size: CodeTheme.fileActionSize)).lineLimit(1)
                    } else if !review.files.isEmpty {
                        DiffStat(additions: review.snapshot?.additions ?? 0, deletions: review.snapshot?.deletions ?? 0)
                    }
                }
                .font(.system(size: CodeTheme.fileLabelSize))
                .foregroundStyle(Color(nsColor: CodeTheme.mutedText))
                .padding(.leading, 4)
            }
            Spacer(minLength: 4)
            ViewThatFits(in: .horizontal) {
                diffControls.fixedSize()
                Dropdown(width: 230, compact: true, showsChevron: false, options: viewOptions) {
                    DiffIcon.more.label(size: 16)
                }.accessibilityLabel("Diff view options")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .overlay(alignment: .bottom) { Color(nsColor: CodeTheme.headerRule).frame(height: 1) }
    }

    private var showingStream: Bool { !review.singleFile && !store.focusingFile && !review.files.isEmpty }
    private var allFolded: Bool { review.files.allSatisfy { review.isFileCollapsed($0.filename, viewed: viewed.files) } }
    private var viewHint: String { store.treeVisible ? "Hide file tree (⌘B)" : "Show file tree (⌘B)" }

    private var diffControls: some View {
        HStack(spacing: 4) {
            if showingStream {
                diffToolIcon(.whitespace, showsWhitespace ? "Hide whitespace-only changes" : "Show whitespace changes", active: !showsWhitespace) {
                    showsWhitespace.toggle()
                }
                HStack(spacing: 2) {
                    diffToolIcon(.stacked, "Stacked diff view", active: !split, size: 24) { split = false }
                    diffToolIcon(.split, "Split diff view", active: split, size: 24) { split = true }
                }.padding(2).background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 7))
                diffToolIcon(.wrap, wraps ? "Disable diff line wrapping" : "Enable diff line wrapping", active: wraps) { wraps.toggle() }
                diffToolIcon(allFolded ? .expand : .collapse, allFolded ? "Expand all files" : "Collapse all files") {
                    review.toggleAllFiles(viewed: viewed.files)
                }
            }
            diffToolIcon(store.focusingFile ? .minimize : .maximize,
                         store.focusingFile ? "Exit full-screen file view" : "Full-screen file view (⇧⌘Return)", action: toggleFullScreen)
            if !store.focusingFile {
                diffToolIcon(.folderTree, viewHint, active: store.treeVisible) { store.toggleTree() }
            }
        }
    }

    private func viewOptions() -> [DropdownOption] {
        var result: [DropdownOption] = []
        if showingStream {
            result += [
                DropdownOption("Stacked diff", icon: "rectangle.split.1x2", selected: !split) { split = false },
                DropdownOption("Split diff", icon: "rectangle.split.2x1", selected: split) { split = true },
                DropdownOption(wraps ? "Disable line wrapping" : "Enable line wrapping", icon: "text.alignleft") { wraps.toggle() },
                DropdownOption(showsWhitespace ? "Hide whitespace-only changes" : "Show whitespace changes", icon: "paragraphsign") { showsWhitespace.toggle() },
                DropdownOption(allFolded ? "Expand all files" : "Collapse all files") { review.toggleAllFiles(viewed: viewed.files) },
            ]
        }
        result.append(DropdownOption(store.focusingFile ? "Exit full-screen file view" : "Full-screen file view", action: toggleFullScreen))
        if !store.focusingFile { result.append(DropdownOption(viewHint) { store.toggleTree() }) }
        return result
    }

    /// Local work also holds changes that are in no commit yet.
    private var allTitle: String { item.local == nil ? "All commits" : "All changes" }

    private var commitControls: some View {
        let title = review.selectedCommit?.messageHeadline ?? allTitle
        let hint = "Choose a commit (⇧⌘O)"
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                Dropdown(width: 448, bordered: true, compact: true, options: commitOptions) {
                    ViewThatFits(in: .horizontal) {
                        Text(title).lineLimit(1).frame(maxWidth: 170, alignment: .leading)
                        Text(review.selectedCommit?.shortID ?? title).lineLimit(1)
                    }.font(.system(size: CodeTheme.fileLabelSize, weight: .medium))
                }
                .accessibilityLabel("Diff scope, " + title)
                .help(hint)
                ForEach([-1, 1], id: \.self) { direction in
                    diffToolIcon(direction < 0 ? .left : .right,
                                 direction < 0 ? "Previous commit (⌥⌘←)" : "Next commit (⌥⌘→)", size: 24) {
                        if let next = review.adjacentCommit(direction) { review.selectCommit(next.oid) }
                    }.disabled(review.adjacentCommit(direction) == nil)
                }
            }.fixedSize(horizontal: true, vertical: false)
            Dropdown(width: 448, compact: true, showsChevron: false, options: commitOptions) {
                DiffIcon.commit.label()
            }.accessibilityLabel("Diff scope, " + title).help(hint)
        }.frame(minWidth: 28, alignment: .leading)
    }

    private func commitOptions() -> [DropdownOption] {
        [DropdownOption(allTitle, selected: review.commit == nil) { review.selectCommit(nil) }] +
        review.commits.reversed().map { commit in
            DropdownOption(commit.messageHeadline, id: commit.oid, detail: commit.shortID, selected: review.commit == commit.oid) {
                review.selectCommit(commit.oid)
            }
        }
    }

    private enum EditorPhase { case loading, failed, stream, file, empty }

    private var editorPhase: EditorPhase {
        if review.filesLoading { return .loading }
        if review.filesError != nil, review.snapshot == nil { return .failed }
        if let snapshot = review.snapshot, !snapshot.files.isEmpty, !review.singleFile, !store.focusingFile { return .stream }
        return review.selectedFile == nil ? .empty : .file
    }

    @ViewBuilder private var editor: some View {
        if review.filesLoading {
            ProgressView("Loading changes…").controlSize(.small).transition(.opacity)
        } else if let error = review.filesError, review.snapshot == nil {
            ReviewError(message: error) { review.retry += 1 }.transition(.opacity)
        } else if let snapshot = review.snapshot, !snapshot.files.isEmpty, !review.singleFile, !store.focusingFile {
            let collapsed = Set(snapshot.indices.keys.filter { review.isFileCollapsed($0, viewed: viewed.files) })
            DiffStream(snapshot: snapshot, review: review, collapsed: collapsed, viewed: viewed, viewedVersion: viewed.version, reveal: review.revealRequest, fontSize: store.codeFontSize, item: item, client: store.client,
                       options: DiffPresentation(split: split, wraps: wraps, showsWhitespace: showsWhitespace), chrome: chromeHeight, foldable: headerHeight)
                .transition(.opacity)
        } else if let file = review.selectedFile {
            FileEditor(file: file, item: item, review: review, client: store.client, fontSize: store.codeFontSize, canReturn: !store.focusingFile).id(file.sha + "/" + file.id)
                .transition(.opacity)
        } else {
            if let local = item.local, review.commit == nil {
                ContentUnavailableView {
                    Label("No changes", systemImage: "checkmark.circle").font(.system(size: 16, weight: .medium))
                } description: {
                    Text(local.head == nil ? "Your files match \(local.baseTitle). Edit a file and come back, or compare with another branch."
                         : "\(local.branch) has nothing that \(local.baseTitle) doesn’t. Swap them to look the other way.")
                        .font(.system(size: 13)).foregroundStyle(Ink.dim)
                } actions: {
                    if local.head != nil {
                        Button("Swap branches") { Task { await store.local.swap() } }.buttonStyle(ReviewButtonStyle(tone: .secondary))
                    }
                    Button("Choose branch") { store.chooseCompareBranch() }.buttonStyle(ReviewButtonStyle(tone: .secondary))
                }.transition(.opacity)
            } else {
                ContentUnavailableView("No changed files", systemImage: "doc.on.doc").transition(.opacity)
            }
        }
    }
}

private struct FileEditor: View {
    let file: ChangedFile
    let item: InboxItem
    @Bindable var review: ReviewSession
    let client: GitHubClient
    let fontSize: CGFloat
    let canReturn: Bool
    @State private var source: String?
    @State private var failure: String?
    @State private var retry = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private func commentForRows(_ rows: ClosedRange<Int>) -> FileCommentTarget? {
        guard let snapshot = review.snapshot, let index = snapshot.indices[file.filename] else { return nil }
        let lines = snapshot.lines[index]
        let range: ReviewLineRange?
        if review.mode == .diff {
            guard lines.indices.contains(rows.lowerBound), lines.indices.contains(rows.upperBound) else { return nil }
            range = PatchLine.commentRange(lines[rows])
        } else {
            let left = file.status == "removed"
            let first = rows.lowerBound + 1, last = rows.upperBound + 1
            guard let start = lines.firstIndex(where: { (left ? $0.old : $0.new) == first }),
                  let end = lines[start...].firstIndex(where: { (left ? $0.old : $0.new) == last }),
                  !lines[start...end].contains(where: { $0.kind == .hunk }) else { return nil }
            range = ReviewLineRange(side: left ? .left : .right, lines: first...last)
        }
        guard let range else { return nil }
        return review.commentTarget(path: file.filename, range: range, item: item)
    }

    private func findReferences(_ name: String) { review.findReferences(name, item: item, client: client) }

    var body: some View {
        let viewed = review.cache.viewed(on: item)
        let collapsed = review.isFileCollapsed(file.filename, viewed: viewed.files)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                if canReturn {
                    Button { review.singleFile = false; review.mode = .diff; review.reveal(file.filename, expand: false) } label: {
                        Label { Text("All changes") } icon: { DiffIcon.left.label(size: 12) }
                    }.buttonStyle(.plain).font(.caption)
                    Divider().frame(height: 14)
                }
                diffToolIcon(collapsed ? .right : .down, collapsed ? "Expand file" : "Collapse file", size: 24) {
                    review.fileFolds[file.filename] = !collapsed
                }
                Text(file.filename).font(.system(size: CodeTheme.fileLabelSize)).lineLimit(1).truncationMode(.middle)
                    .help(file.previousFilename.map { "\($0) → \(file.filename)" } ?? file.filename)
                Spacer(minLength: 3)
                Toggle("Viewed", isOn: Binding(get: { viewed.files[file.filename] == true }, set: { _ in
                    review.toggleViewed(file.filename, item: item, client: client, extend: NSEvent.modifierFlags.contains(.shift))
                })).toggleStyle(.checkbox).controlSize(.small)
                    .disabled(viewed.files[file.filename] == nil || viewed.pending.contains(file.filename))
                if item.local == nil {
                    diffToolIcon(.message, "Comment on file") {
                        review.fileComment = review.commentTarget(path: file.filename, range: nil, item: item)
                    }.disabled(review.commentTarget(path: file.filename, range: nil, item: item) == nil)
                }
                DiffStat(additions: file.additions, deletions: file.deletions)
                Picker("View", selection: $review.mode) {
                    ForEach(FileMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).controlSize(.mini).frame(width: 78)
                diffToolIcon(.search, "Find in file (⌘F)") { NotificationCenter.default.post(name: .findReviewText, object: nil) }
            }.padding(.horizontal, 10).frame(height: CodeTheme.fileHeaderHeight).background(Ink.detail)
            Color(nsColor: CodeTheme.headerRule).frame(height: 1)
            Group {
                if collapsed { Color.clear }
                else if let asset = file.asset, asset != .vector || review.mode == .diff {
                    // Binary assets preview the same way in Diff and File modes. An SVG
                    // previews in Diff and shows its XML in File.
                    ScrollView {
                        AssetPreview(file: file, kind: asset, item: item, review: review, client: client, compact: false).padding(20)
                    }
                } else if review.mode == .diff {
                    if let patch = file.patch, !patch.isEmpty {
                        CodeTextView(text: patch, path: file.filename, mode: .diff, identity: "\(item.id)/\(review.commit ?? "all")/\(file.id)/\(file.sha)/\(item.pr.diffRevision)", fontSize: fontSize, commentForRows: commentForRows, compose: { review.fileComment = $0 }, findReferences: findReferences, findOnOpen: review.findOnOpen ? { review.findOnOpen = false } : nil)
                    } else {
                        VStack(spacing: 10) {
                            PatchRecoveryRow(file: file, item: item, review: review, client: client)
                            if let previous = file.previousFilename { Text(previous + " → " + file.filename).font(.caption) }
                            Button("View full file") { review.mode = .source }
                        }
                    }
                } else if let failure { ReviewError(message: failure) { retry += 1 } }
                else if let source {
                    if source.isEmpty { Text("Empty file").foregroundStyle(Ink.dim) }
                    else { CodeTextView(text: source, path: file.filename, mode: .source, identity: "blob/" + file.sha, fontSize: fontSize, commentForRows: commentForRows, compose: { review.fileComment = $0 }, findReferences: findReferences, findOnOpen: review.findOnOpen ? { review.findOnOpen = false } : nil) }
                } else { ProgressView("Loading file…").controlSize(.small) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(Motion.swap(reduceMotion), value: review.mode)
        }.task(id: "\(review.mode)/\(file.sha)/\(retry)") {
            source = nil
            failure = nil
            guard review.mode == .source, file.asset == nil || file.asset == .vector else { return }
            do {
                let result = try await review.cache.source(file, item: item, client: client)
                if !Task.isCancelled { source = result }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }
}

struct PatchRecoveryRow: View {
    let file: ChangedFile
    let item: InboxItem
    let review: ReviewSession
    let client: GitHubClient
    var body: some View {
        let key = review.recoveryKey(file, item: item)
        let loading = review.recovering.contains(key)
        let failure = review.recoveryErrors[key]
        HStack(spacing: 8) {
            if file.additions == 0 && file.deletions == 0 {
                Text(file.previousFilename.map { "Renamed from " + $0 } ?? "No text changes reported.")
            } else {
                Button(failure == nil ? "Load diff" : "Retry") { review.startRecovery(file, item: item, client: client) }
                    .buttonStyle(.link).disabled(loading)
                Text(failure ?? (loading ? "Comparing revisions…" : item.local == nil ? "GitHub omitted this patch." : "This diff is large."))
                    .lineLimit(1).truncationMode(.tail).help(failure ?? "")
            }
        }.font(.caption).foregroundStyle(Ink.dim)

    }
}

struct ReviewError: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Text(message).font(.caption).foregroundStyle(Ink.dim).textSelection(.enabled)
            Button("Retry", action: retry)
        }.padding()
    }
}

struct DiffStat: View {
    let additions: Int
    let deletions: Int
    var body: some View {
        HStack(spacing: 5) {
            Text("+\(additions)").foregroundStyle(Color(nsColor: CodeTheme.additionStat))
            Text("−\(deletions)").foregroundStyle(Color(nsColor: CodeTheme.deletionStat))
        }.font(.system(size: CodeTheme.fileActionSize, design: .monospaced)).fixedSize()
    }
}

@MainActor func toolIcon(_ symbol: String, _ help: String, size: CGFloat = ControlSize.regular,
                         action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: symbol) }
        .buttonStyle(IconButtonStyle(size: size)).help(help).accessibilityLabel(help)
}

@MainActor func diffToolIcon(_ icon: DiffIcon, _ help: String, active: Bool = false, size: CGFloat = 28,
                             action: @escaping () -> Void) -> some View {
    Button(action: action) { icon.label() }
        .buttonStyle(DiffToolbarButtonStyle(active: active, size: size))
        .help(help)
        .accessibilityLabel(help)
}

private struct DiffToolbarButtonStyle: ButtonStyle {
    let active: Bool
    let size: CGFloat?
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        configuration.label
            .frame(width: size, height: size)
            .foregroundStyle(Color(nsColor: size == nil || active || hovered ? CodeTheme.headerText : CodeTheme.mutedText))
            .background(Color.white.opacity(configuration.isPressed ? 0.10 : hovered ? 0.08 : active ? 0.04 : 0), in: shape)
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.4)
            .onHover { hovered = $0 && enabled }
    }
}

private struct DiffFileTreeInset: ViewModifier {
    let review: ReviewSession
    let chrome: CGFloat
    let scrolling: Bool

    func body(content: Content) -> some View {
        content.padding(.top, max(0, chrome - (scrolling ? review.headerScroll : 0)))
    }
}
