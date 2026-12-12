import AppKit
import Foundation
import Testing
@testable import GitHubCore
@testable import GodsView

@Test func patchNumbersRestartAtEveryHunkAndSkipMissingNewlineMarkers() {
    let lines = PatchLine.parse("@@ -2,3 +7,2 @@ run\n before\n-first\n-last\n+new\n\\ No newline at end of file\n@@ -20,0 +30 @@\n+🌿")
    #expect(lines.map(\.old) == [nil, 2, 3, 4, nil, nil, nil, nil])
    #expect(lines.map(\.new) == [nil, 7, nil, nil, 8, nil, nil, 30])
    #expect(lines.last?.kind == .addition)
}

@Test func filteredTreeRevealsMatchesInsideCollapsedFolders() {
    let files = ["src/sub/a.swift", "src/b.txt", "README.md"].map {
        ChangedFile(filename: $0, previousFilename: nil, status: "modified", sha: "blob", additions: 2, deletions: 1, patch: nil)
    }
    let collapsed = FileTreeRow.visible(FileTreeRow.index(files), filter: "", collapsed: ["src"])
    #expect(collapsed.map(\.path) == ["src", "README.md"])
    let found = FileTreeRow.visible(FileTreeRow.index(files), filter: "A.SWIFT", collapsed: ["src"])
    #expect(found.map(\.path) == ["src", "src/sub", "src/sub/a.swift"])
    #expect(found.map(\.depth) == [0, 1, 2])
}

@Test func hideViewedKeepsUnviewedPathsAndPrunesEmptyFolders() {
    let index = FileTreeRow.index(["src/icons/a.png", "src/icons/b.png", "src/seen/c.png", "README.md"].map {
        ChangedFile(filename: $0, previousFilename: nil, status: "modified", sha: "blob", additions: 1, deletions: 0, patch: nil)
    })
    let viewed = ["src/icons/a.png": true, "src/seen/c.png": true, "README.md": false]
    let shown = FileTreeRow.visible(index, filter: "", collapsed: [], hiding: viewed)
    #expect(shown.map(\.path) == ["src", "src/icons", "src/icons/b.png", "README.md"])
    let collapsed = FileTreeRow.visible(index, filter: "", collapsed: ["src/icons"], hiding: viewed)
    #expect(collapsed.map(\.path) == ["src", "src/icons", "README.md"])
    let searched = FileTreeRow.visible(index, filter: ".PNG", collapsed: ["src"], hiding: viewed)
    #expect(searched.map(\.path) == ["src", "src/icons", "src/icons/b.png"])
}

@MainActor @Test func commitNavigationKeepsTheFilePathAndDropsPreviousPatches() {
    let review = ReviewSession()
    review.commits = ["a", "b"].map { ReviewCommit(oid: $0, messageHeadline: $0) }
    review.path = "a.swift"
    review.snapshot = ReviewSnapshot([ChangedFile(filename: "a.swift", previousFilename: nil, status: "added", sha: "blob", additions: 1, deletions: 0, patch: "+new")])
    #expect(review.adjacentCommit(1)?.oid == "a")
    review.selectCommit("b")
    #expect(review.path == "a.swift" && review.files.isEmpty && review.filesLoading)
    #expect(review.adjacentCommit(-1)?.oid == "a" && review.adjacentCommit(1) == nil)
    review.selectCommit(nil)
    #expect(review.commit == nil)
}

@MainActor @Test func pullRequestSidebarIsOptInAndSitsOutsideTheReviewWidth() {
    let defaults = UserDefaults(suiteName: "godsview.tests.\(UUID().uuidString)")!
    let store = Workspace(preferences: defaults)
    #expect(!store.pullRequestSidebarEnabled && !store.pullRequestSidebarShown)
    store.togglePullRequestSidebar()
    #expect(!store.pullRequestSidebarShown)
    store.pullRequestSidebarEnabled = true
    #expect(store.pullRequestSidebarShown && defaults.bool(forKey: "pullRequestSidebarEnabled"))
    #expect(Workspace(preferences: defaults).pullRequestSidebarEnabled)
    store.togglePullRequestSidebar()
    #expect(!store.pullRequestSidebarShown)
}

@MainActor @Test func t3PanelKeepsTheDiffAndPanelControlsInTheWindow() {
    let store = Workspace()
    // With the pull request list open, the tree, diff and T3 compete for what is left.
    store.pullRequestSidebarEnabled = true
    store.windowWidth = 960
    store.review.tab = .summary
    store.review.toggleT3()
    #expect(store.review.t3PanelOpen)
    #expect(store.treeVisible)
    #expect(store.windowWidth - 2 * store.sidebarWidth - store.t3Width >= Workspace.minimumDiffWidth)

    store.windowWidth = 855
    #expect(!store.treeVisible && store.review.showTree)
    #expect(WorkspaceNavigation(store).tree)
    #expect(store.windowWidth - store.sidebarWidth - store.t3Width >= Workspace.minimumDiffWidth)
    store.toggleTree()
    #expect(store.treeVisible && !store.review.t3PanelOpen)

    store.review.toggleT3()
    store.windowWidth = 1440
    #expect(store.treeVisible && store.t3Width == 380)
    store.review.toggleT3()
    #expect(store.treeVisible && !store.review.t3PanelOpen)
}

@MainActor @Test func manualHeaderToggleFoldsAndRestoresTheHeader() {
    let review = ReviewSession()
    review.toggleHeader()
    #expect(review.headerCollapsed && !review.automaticallyFoldHeader)
    review.toggleHeader()
    #expect(!review.headerCollapsed)
}

private actor SlowPullFiles: CommandRunning {
    private var continuation: CheckedContinuation<Data, Never>?
    var waiting: Bool { continuation != nil }
    private let file = #"{"filename":"selected.swift","sha":"abc","status":"added","additions":1,"deletions":0,"patch":"+new"}"#

    func run(_ arguments: [String], token: String?, input: Data?) async throws -> Data {
        if arguments.starts(with: ["auth", "token"]) { return Data("fixture".utf8) }
        if arguments.contains(where: { $0.contains("/commits/") }) {
            return Data(#"[{"files":[\#(file)]}]"#.utf8)
        }
        return await withCheckedContinuation { continuation = $0 }
    }

    func finish() { continuation?.resume(returning: Data("[[]]".utf8)); continuation = nil }
}

@MainActor @Test func delayedPullDiffCannotOverwriteANewerCommit() async throws {
    let prJSON = """
    {"id":"id","number":1,"title":"T","repository":{"nameWithOwner":"r/p"},"url":"https://github.com/r/p/pull/1",
    "updatedAt":0,"isDraft":false,"headRefName":"head","baseRefName":"base","bodyText":"","additions":1,"deletions":0,
    "changedFiles":1,"labels":{"nodes":[]}}
    """
    let pr = try JSONDecoder().decode(PullRequest.self, from: Data(prJSON.utf8))
    let item = InboxItem(account: "r", pr: pr, queues: [.authored])
    let cli = SlowPullFiles()
    let client = GitHubClient(cli: cli)
    let review = ReviewSession()
    let pending = Task { await review.loadFiles(item, client: client) }
    for _ in 0..<100 where !(await cli.waiting) { try await Task.sleep(for: .milliseconds(2)) }
    try #require(await cli.waiting)
    review.selectCommit("new")
    await review.loadFiles(item, client: client)
    await cli.finish()
    await pending.value
    #expect(review.commit == "new" && review.path == "selected.swift" && !review.filesLoading)
}

@Test func searchNamesTheHiddenFieldThatMatched() throws {
    let data = """
    {"id":"p","number":7,"title":"Fix login","url":"https://github.com/acme/app/pull/7",
    "repository":{"nameWithOwner":"acme/app"},"author":{"login":"rivera"},"updatedAt":0,"isDraft":false,
    "headRefName":"feat/oauth-retry","baseRefName":"main","bodyText":"","additions":0,"deletions":0,
    "changedFiles":0,"labels":{"nodes":[]}}
    """
    let item = InboxItem(account: "sam", pr: try JSONDecoder().decode(PullRequest.self, from: Data(data.utf8)), queues: [])
    #expect(PRMatch.hiddenContext(item, query: "oauth") == "branch feat/oauth-retry")
    #expect(PRMatch.hiddenContext(item, query: "login rivera") == "by rivera")
    #expect(PRMatch.hiddenContext(item, query: "acme/app") == nil)
    #expect(PRMatch.hiddenContext(item, query: "") == nil)
}

@Test func diffRowsAnnounceChangeTypeAndLineNumbers() {
    let lines = PatchLine.parse("@@ -4,2 +4,2 @@\n-old\n+new\n same")
    #expect(lines[1].spokenLabel == "Removed, old line 4: old")
    #expect(lines[2].spokenLabel == "Added, new line 4: new")
    #expect(lines[3].spokenLabel == "Old line 5, new line 5: same")
}

@Test func hunkHeadersReadAsLineRangesAndChangedNumbersTakeTheChangeColor() {
    let lines = PatchLine.parse("@@ -8,14 +8,15 @@ carousels: settled\n-old\n+new\n same")
    #expect(lines[0].hunkTitle == "Lines 8–22 (was 8–21)  ·  carousels: settled")
    #expect(PatchLine.parse("@@ -1 +1 @@")[0].hunkTitle == "Line 1")
    #expect(PatchLine.parse("@@ -0,0 +1,26 @@")[0].hunkTitle == "Added lines 1–26")
    #expect(PatchLine.parse("@@ -1,10 +0,0 @@")[0].hunkTitle == "Removed lines 1–10")
    // Like T3 Code: no +/− column; the number is colored and the edge bar marks the change.
    #expect(lines[1].attributed(path: "a.txt").string.hasPrefix(" 8  old"))
    #expect(lines[2].attributed(path: "a.txt").string.hasPrefix(" 8  new"))
    #expect(lines[3].attributed(path: "a.txt").string.hasPrefix(" 9  same"))
    func numberColor(_ line: PatchLine) -> NSColor? {
        line.attributed(path: "a.txt").attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor
    }
    #expect(numberColor(lines[1]) == CodeTheme.deletionNumber)
    #expect(numberColor(lines[2]) == CodeTheme.additionNumber)
    #expect(numberColor(lines[3]) == CodeTheme.gutterText)
}

@Test func separatorsCountTheUnchangedLinesBetweenHunks() {
    let lines = PatchLine.parse("@@ -14,3 +16,3 @@ jobs:\n a\n-b\n+c\n@@ -31,2 +34,2 @@\n d\n e\n@@ -1 +1 @@")
    let titles = PatchLine.separatorTitles(lines)
    #expect(titles[0] == "15 unmodified lines  ·  jobs:")
    #expect(titles[4] == "15 unmodified lines")
    // A hunk with nothing hidden above it keeps its line range.
    #expect(titles[7] == "Line 1")
}

@Test func changedWordsAreFoundBetweenPairedLines() {
    let (old, new) = WordDiff.compare("run: npx eslint src", "run: npm run lint:files -- src App.tsx")
    let oldText = "run: npx eslint src" as NSString, newText = "run: npm run lint:files -- src App.tsx" as NSString
    #expect(old.map { oldText.substring(with: $0) } == ["npx eslint"])
    #expect(new.map { newText.substring(with: $0) } == ["npm run lint:files --", "App.tsx"])
    // Only paired lines get word tints; the unpaired addition does not.
    let lines = PatchLine.parse("@@ -1,2 +1,3 @@\n-let a = 1\n+let a = 2\n+let b = 3")
    let emphasis = WordDiff.emphasis(lines)
    #expect(emphasis[1] == [NSRange(location: 8, length: 1)] && emphasis[2] == [NSRange(location: 8, length: 1)])
    #expect(emphasis[3] == nil)
}

@Test func exactPRIdentifiersRankFirst() throws {
    func item(_ number: Int, _ title: String) throws -> InboxItem {
        let data = """
        {"id":"p\(number)","number":\(number),"title":"\(title)","url":"https://github.com/acme/app/pull/\(number)",
        "repository":{"nameWithOwner":"acme/app"},"updatedAt":0,"isDraft":false,"headRefName":"b","baseRefName":"main",
        "bodyText":"","additions":0,"deletions":0,"changedFiles":0,"labels":{"nodes":[]}}
        """
        return InboxItem(account: "sam", pr: try JSONDecoder().decode(PullRequest.self, from: Data(data.utf8)), queues: [])
    }
    let items = [try item(1234, "Bump to 12"), try item(12, "Fix login")]
    #expect(PRMatch.rankExact(items, query: "#12").map(\.pr.number) == [12, 1234])
    #expect(PRMatch.rankExact(items, query: "acme/app#12").map(\.pr.number) == [12, 1234])
    #expect(PRMatch.rankExact(items, query: "bump").map(\.pr.number) == [1234, 12])
}

@Test func gutterFitsTheLargestLineNumberInEachFile() {
    let longPatch = "@@ -12340,2 +12340,2 @@\n-old\n+new"
    let lines = PatchLine.parse(longPatch)
    let digits = CodeTheme.digits(for: 12341)
    #expect(digits == 5)
    #expect(CodeTheme.digits(for: 87) == 2)
    #expect(lines[2].attributed(path: "a.txt", digits: digits).string.hasPrefix("12340  new"))
    let snapshot = ReviewSnapshot([
        ChangedFile(filename: "a.txt", previousFilename: nil, status: "modified", sha: "s",
                    additions: 1, deletions: 1, patch: longPatch),
        ChangedFile(filename: "b.txt", previousFilename: nil, status: "modified", sha: "t",
                    additions: 1, deletions: 1, patch: "@@ -1 +1 @@\n-old\n+new"),
    ])
    #expect(snapshot.lineDigits == [5, 2])
}

@Test func compactFileTreeKeepsRealPathsForFilteringAndFolding() {
    let snapshot = ReviewSnapshot(["docs/guide/how-to/edit.md", "src/core/init.swift", "src/main.swift"].map {
        ChangedFile(filename: $0, previousFilename: nil, status: "added", sha: $0,
                    additions: 1, deletions: 0, patch: nil)
    })
    #expect(snapshot.tree.map(\.name) == ["docs/guide/how-to", "edit.md", "src", "core", "init.swift", "main.swift"])
    #expect(snapshot.tree.map(\.depth) == [0, 1, 0, 1, 2, 1])
    let collapsed = FileTreeRow.visible(snapshot.tree, filter: "", collapsed: ["docs/guide/how-to"])
    #expect(collapsed.compactMap(\.file).count == 2)
    let filtered = FileTreeRow.visible(snapshot.tree, filter: "edit", collapsed: ["docs/guide/how-to"])
    #expect(filtered.map(\.path) == ["docs/guide/how-to", "docs/guide/how-to/edit.md"])
}

@MainActor @Test func codeFontSizeClampsPersistsAndScalesGutter() {
    let suite = "GodsView.fontSize.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = Workspace(preferences: defaults)
    #expect(store.codeFontSize == CodeTheme.defaultFontSize)
    store.stepCodeFontSize(1)
    #expect(store.codeFontSize == CodeTheme.defaultFontSize + 1)
    store.stepCodeFontSize(10)
    #expect(store.codeFontSize == CodeTheme.maxFontSize)

    let restored = Workspace(preferences: defaults)
    #expect(restored.codeFontSize == CodeTheme.maxFontSize)
    restored.stepCodeFontSize(-20)
    #expect(restored.codeFontSize == CodeTheme.minFontSize)
    restored.resetCodeFontSize()
    #expect(restored.codeFontSize == CodeTheme.defaultFontSize)

    #expect(CodeTheme.gutterWidth(4, fontSize: CodeTheme.maxFontSize) > CodeTheme.gutterWidth(4, fontSize: CodeTheme.minFontSize))
    let line = PatchLine.parse("+let x = 1")[0]
    let styled = line.attributed(path: "a.swift", digits: 4, fontSize: 15)
    let font = styled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
    #expect(font?.pointSize == 15)
}

@Test func longDiffLinesWrapUnderTheCodeColumnInsteadOfScrollingSideways() {
    let long = String(repeating: "word ", count: 60)
    let snapshot = ReviewSnapshot([ChangedFile(filename: "a.txt", previousFilename: nil, status: "modified", sha: "s",
                                               additions: 2, deletions: 0, patch: "@@ -1 +1,2 @@\n+short\n+" + long)])
    // Bounds never undercount: tabs take eight columns and non-ASCII characters two.
    #expect(PatchLine(text: "+\ta", old: nil, new: 1, kind: .addition).columnBound == 9)
    #expect(PatchLine(text: "+🌿é", old: nil, new: 1, kind: .addition).columnBound == 4)
    #expect(snapshot.columns[0][2] == long.utf8.count)

    let layouts = DiffLineLayouts()
    let advance = CodeTheme.advance(for: CodeTheme.defaultFontSize)
    let width = advance * 80
    #expect(layouts.lineCount(file: 0, line: 1, snapshot: snapshot, width: width) == 1)
    let count = layouts.lineCount(file: 0, line: 2, snapshot: snapshot, width: width)
    #expect(count == 4)
    // The measured count matches the drawn lines, so row heights and drawing agree.
    let drawn = layouts.layout(file: 0, line: 2, snapshot: snapshot).lines(width: width)
    #expect(drawn.count == count)
    for piece in drawn { #expect(CTLineGetTypographicBounds(piece, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(piece) <= width) }
    #expect(CodeTheme.diffRowHeight(lines: 4) == 4 * CodeTheme.lineHeight())
}

@Test func summaryQuickActionAsksForAShortPlainOverview() {
    let prompt = T3Prompts.summary
    #expect(prompt.hasPrefix("Quick overview of this PR"))
    #expect(prompt.contains("one short paragraph") && prompt.contains("3–5 bullets") && prompt.contains("Avoid jargon"))
    #expect(!prompt.contains("\n"))
}

@Test func textSelectionCopiesCharactersWithoutLineNumbersAcrossRows() {
    let selection = DiffTextSelection(anchor: DiffTextPosition(row: 8, offset: 2),
                                      head: DiffTextPosition(row: 5, offset: 1))
    let code = [5: "a🌿", 6: "", 8: "xyz"]
    #expect(selection.copy(using: { code[$0] }) == "🌿\n\nxy")
    #expect(selection.range(in: 8, length: 3) == NSRange(location: 0, length: 2))
}

@Test func splitDiffPairsEditsAndPreservesOldAndNewLineNumbers() throws {
    let lines = PatchLine.parse("@@ -4,3 +8,4 @@\n same\n-old\n+new\n+extra\n end")
    let projected = DiffDisplayLine.make(lines, options: DiffPresentation(split: true))
    #expect(projected[0].spansColumns)
    #expect(projected.map(\.old) == [0, 1, 2, nil, 5])
    #expect(projected.map(\.new) == [0, 1, 3, 4, 5])
    #expect(lines[1].attributed(path: "a.swift", column: .old).string.hasPrefix(" 4  "))
    #expect(lines[1].attributed(path: "a.swift", column: .new).string.hasPrefix(" 8  "))
    #expect(PatchLine.commentRange(lines[1...2], on: .left)?.lines == 4...5)
}

@Test func hidingWhitespaceKeepsHunksWithContentChanges() {
    let lines = PatchLine.parse("@@ -1 +1 @@\n-old  value\n+old value\n@@ -6 +6 @@\n-old\n+new")
    let projected = DiffDisplayLine.make(lines, options: DiffPresentation(showsWhitespace: false))
    #expect(projected.map(\.new) == [3, 4, 5])
}
