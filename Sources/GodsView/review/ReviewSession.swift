import SwiftUI
import Foundation
import GitHubCore
import Observation

enum ReviewTab: String, Codable, CaseIterable { case summary = "Summary", discussion = "Discussion", code = "Code" }
enum FileMode: String, Codable, CaseIterable { case diff = "Diff", source = "File" }
enum PaletteMode: String, Identifiable { case global, files, commits, branches, heads; var id: Self { self } }

enum ReviewSheet: String, Identifiable {
    case comment, close, merge
    var id: Self { self }
}

@MainActor @Observable
final class ReviewSession {
    var fileComment: FileCommentTarget?
    /// The T3 column beside the file tree, and what it should do when it next appears.
    var t3Visible = false
    var t3Request: T3PaneRequest?
    var t3PanelOpen: Bool { t3Visible && tab == .code }

    /// The references panel shares the right column with T3; opening one closes the other.
    var references: ReferenceSearch?
    var referencesVisible = false
    var referencesOpen: Bool { referencesVisible && references != nil && tab == .code }
    var rightPanelOpen: Bool { t3PanelOpen || referencesOpen }
    func closeRightPanel() {
        t3Visible = false
        referencesVisible = false
    }

    func toggleT3() {
        if t3PanelOpen { t3Visible = false }
        else { openT3() }
    }

    /// Local work has no pull request, so GitHub comments and T3's PR tools do not apply.
    var isLocal = false

    func openT3(_ request: T3PaneRequest = .ask(nil)) {
        guard !isLocal else { return }
        tab = .code
        referencesVisible = false
        t3Visible = true
        t3Request = request
    }

    /// Searches the PR's repository, at the commit being reviewed, for uses of `name`.
    func findReferences(_ name: String, item: InboxItem, client: GitHubClient) {
        guard ReferenceScanner.isIdentifier(name),
              let sha = commit ?? item.pr.headRefOid else { return }
        tab = .code
        t3Visible = false
        referencesVisible = true
        let repository = item.local?.folder ?? item.pr.repository.nameWithOwner
        if let references, references.name == name, references.commit == sha, references.repository == repository,
           case .done = references.phase { return }
        references?.cancel()
        let search = ReferenceSearch(name: name, repository: repository, commit: sha)
        references = search
        search.start(account: item.account, client: client)
    }
    func askAbout(_ text: String) { openT3(.ask(text)) }
    func commentTarget(path: String, range: ReviewLineRange?, item: InboxItem) -> FileCommentTarget? {
        guard item.local == nil, loadedScope == (commit ?? item.pr.diffRevision), let sha = commit ?? item.pr.headRefOid,
              snapshot?.indices[path] != nil else { return nil }
        return FileCommentTarget(path: path, commit: sha, range: range)
    }

    var sheet: ReviewSheet?
    var tab = ReviewTab.code
    var mode = FileMode.diff
    var commit: String?
    var commits: [ReviewCommit] = []
    let cache: ReviewCache
    init(cache: ReviewCache = ReviewCache()) {
        self.cache = cache
        grouping = FileGrouping(rawValue: UserDefaults.standard.string(forKey: FileGrouping.preferenceKey) ?? "") ?? .folders
        aiGroups.onChange = { [weak self] in self?.arrange() }
    }
    var snapshot: ReviewSnapshot?
    /// The diff as it loaded, in folder order. `snapshot` is this, arranged by `grouping`.
    private var source: ReviewSnapshot?
    let aiGroups = AIFileGroups()
    var grouping = FileGrouping.folders {
        didSet {
            guard grouping != oldValue else { return }
            UserDefaults.standard.set(grouping.rawValue, forKey: FileGrouping.preferenceKey)
            arrange()
        }
    }

    /// Puts the loaded files in the chosen order. AI uses Type sections until T3 answers.
    private func arrange() {
        guard let source else { return }
        switch grouping {
        case .folders: snapshot = source
        case .ai where aiGroups.phase == .done: snapshot = source.grouped(by: aiGroups.group(for:))
        case .kind, .ai: snapshot = source.grouped { FileKind.classify($0).group }
        }
    }

    /// Asks T3 to group the files of the loaded diff.
    func groupWithAI(_ item: InboxItem) {
        grouping = .ai
        aiGroups.start(item, paths: (source ?? snapshot)?.files.map(\.filename) ?? [])
    }
    var files: [ChangedFile] { snapshot?.files ?? [] }
    var fileFolds: [String: Bool] = [:]
    var revealRequest = 0
    /// A passive diff scroll only asks the file tree to move after the gesture settles.
    var treeFollowRequest = 0
    var singleFile = false
    var automaticallyFoldHeader = true
    var headerCollapsed = false
    /// How far the folded header rows travel: the context and navigation rows.
    static let foldDistance: CGFloat = WorkspaceHeaderRow.context.rawValue + WorkspaceHeaderRow.navigation.rawValue
    /// How many points of the PR header have scrolled away with the diff. Only an offset
    /// reads it, so following the scroll never re-lays out the window.
    var headerScroll: CGFloat = 0

    func toggleHeader() {
        automaticallyFoldHeader = false
        headerCollapsed.toggle()
    }
    var findOnOpen = false
    func reveal(_ path: String, expand: Bool = true) {
        self.path = path
        if expand { fileFolds[path] = false }
        revealRequest += 1
    }

    func isFileCollapsed(_ path: String, viewed: [String: Bool]) -> Bool {
        fileFolds[path] ?? (viewed[path] == true)
    }

    func toggleAllFiles(viewed: [String: Bool]) {
        let collapse = !files.allSatisfy { isFileCollapsed($0.filename, viewed: viewed) }
        fileFolds = (snapshot?.indices ?? [:]).mapValues { _ in collapse }
    }

    private var viewedAnchor: (scope: String, path: String)?

    func toggleViewed(_ path: String, item: InboxItem, client: GitHubClient, extend: Bool = false) {
        guard let viewed = cache.viewed(on: item).files[path] else { return }
        let scope = item.id + "/" + (commit ?? item.pr.diffRevision)
        var paths = [path]
        if extend, let snapshot, let viewedAnchor, viewedAnchor.scope == scope,
           let start = snapshot.indices[viewedAnchor.path], let end = snapshot.indices[path] {
            paths = snapshot.files[min(start, end)...max(start, end)].map(\.filename)
        }
        viewedAnchor = (scope, path)
        setViewed(!viewed, paths: paths, item: item, client: client)
    }

    func setViewed(_ viewed: Bool, paths: [String], item: InboxItem, client: GitHubClient) {
        let changed = cache.viewed(on: item).set(viewed, paths: paths, item: item, client: client)
        if viewed {
            for path in changed where fileFolds[path] == false { fileFolds.removeValue(forKey: path) }
        }
    }

    var path: String?
    var filter = ""
    var filesLoading = true
    var commitsLoading = true
    var filesError: String?
    var commitsError: String?
    var retry = 0
    var showTree = true
    var selectedFile: ChangedFile? { path.flatMap { snapshot?.indices[$0] }.map { files[$0] } }
    var selectedCommit: ReviewCommit? { commits.first { $0.oid == commit } }

    var recovering: Set<String> = []
    var recoveryErrors: [String: String] = [:]

    func startRecovery(_ file: ChangedFile, item: InboxItem, client: GitHubClient) {
        let requested = commit
        guard loadedScope == (requested ?? item.pr.diffRevision) else { return }
        let key = recoveryKey(file, item: item)
        guard recovering.insert(key).inserted else { return }
        recoveryErrors[key] = nil
        Task {
            defer { recovering.remove(key) }
            do { try await recover(file, item: item, requested: requested, client: client) }
            catch { recoveryErrors[key] = error.localizedDescription }
        }
    }

    func recoveryKey(_ file: ChangedFile, item: InboxItem) -> String {
        [item.id, commit ?? item.pr.diffRevision, file.sha, file.filename].joined(separator: "/")
    }

    private func recover(_ file: ChangedFile, item: InboxItem, requested: String?, client: GitHubClient) async throws {
        let scope = requested ?? item.pr.diffRevision
        let patch = try await cache.patch(file, item: item, commit: requested, client: client)
        while !Task.isCancelled, scope == loadedScope, requested == commit, let previous = source ?? snapshot,
              let index = previous.indices[file.filename], previous.files[index] == file {
            let updated = await Task.detached(priority: .userInitiated) {
                var files = previous.files
                files[index] = file.withPatch(patch)
                return ReviewSnapshot(files)
            }.value
            guard !Task.isCancelled, scope == loadedScope, requested == commit else { return }
            if (source ?? snapshot) === previous {
                source = updated
                arrange()
                await cache.remember(updated, item: item, commit: requested)
                return
            }
        }
    }

    private var loadedScope: String?
    func selectCommit(_ id: String?) {
        tab = .code
        guard commit != id else { return }
        commit = id
        snapshot = nil
        source = nil
        filesLoading = true
        filesError = nil
        filter = ""
    }

    func adjacentCommit(_ delta: Int) -> ReviewCommit? {
        let index = commit.flatMap { id in commits.firstIndex { $0.oid == id } } ?? -1
        let next = index + delta
        return commits.indices.contains(next) ? commits[next] : nil
    }

    func adjacentFile(_ delta: Int) -> ChangedFile? {
        guard let path, let index = snapshot?.indices[path] else { return nil }
        let next = index + delta
        return files.indices.contains(next) ? files[next] : nil
    }

    func loadCommits(_ item: InboxItem, client: GitHubClient) async {
        commitsLoading = true
        commitsError = nil
        do {
            let result = try await cache.history(item, client: client)
            guard !Task.isCancelled else { return }
            commits = result
            if let commit, !result.contains(where: { $0.oid == commit }) { selectCommit(nil) }
        } catch {
            guard !Task.isCancelled else { return }
            commitsError = error.localizedDescription
        }
        commitsLoading = false
    }

    func loadFiles(_ item: InboxItem, client: GitHubClient) async {
        let requested = commit
        filesLoading = snapshot == nil
        filesError = nil
        do {
            let loaded = try await cache.diff(item, commit: requested, client: client)
            guard !Task.isCancelled, requested == commit else { return }
            loadedScope = requested ?? item.pr.diffRevision
            source = loaded
            aiGroups.show(item)
            if let local = item.local, requested == nil { cache.viewed(on: item).show(loaded.files, in: local) }
            arrange()
            fileFolds = fileFolds.filter { loaded.indices[$0.key] != nil }
            let result = snapshot?.files ?? loaded.files
            if !result.contains(where: { $0.filename == path }) {
                path = (result.first { $0.patch?.isEmpty == false } ?? result.first)?.filename
            }
        } catch {
            guard !Task.isCancelled, requested == commit else { return }
            filesError = error.localizedDescription
            // Retain the last successful snapshot if revalidation fails.
        }
        filesLoading = false
    }
}

/// Emit a folder once, preserving the complete Git path as the selection key.
struct FileTreeRow: Identifiable {
    let path: String
    let name: String
    let depth: Int
    let file: ChangedFile?
    /// Set on the header row that starts a section of a grouped tree.
    var section: FileSection? = nil
    var id: String { (file == nil ? "dir/" : "file/") + path }

    static func index(_ files: [ChangedFile]) -> [Self] {
        var folders = Set<String>()
        var result: [Self] = []
        let sorted = files.sorted { lhs, rhs in
            let a = lhs.filename.split(separator: "/"), b = rhs.filename.split(separator: "/")
            for i in 0..<min(a.count, b.count) where a[i] != b[i] {
                if (i == a.count - 1) != (i == b.count - 1) { return i != a.count - 1 }
                return a[i] < b[i]
            }
            return a.count < b.count
        }
        for file in sorted {
            var path = ""
            let parts = file.filename.split(separator: "/")
            for (index, part) in parts.enumerated() {
                if !path.isEmpty { path += "/" }
                path += part
                let leaf = index == parts.count - 1
                if leaf || folders.insert(path).inserted {
                    result.append(Self(path: path, name: String(part), depth: index, file: leaf ? file : nil))
                }
            }
        }
        return result
    }
}

extension FileTreeRow {
    /// A folder whose only child is another folder shares a row with that child.
    static func compactFolders(_ rows: [Self]) -> [Self] {
        let childCounts = rows.reduce(into: [String: Int]()) { counts, row in
            if let slash = row.path.lastIndex(of: "/") {
                counts[String(row.path[..<slash]), default: 0] += 1
            }
        }
        var compacted: [Self] = []
        var hiddenDepths: [Int] = []
        var index = 0
        while index < rows.count {
            var row = rows[index]
            while let depth = hiddenDepths.last, depth >= row.depth { hiddenDepths.removeLast() }
            var name = row.name
            while row.file == nil, childCounts[row.path] == 1, index + 1 < rows.count, rows[index + 1].file == nil {
                hiddenDepths.append(row.depth)
                index += 1
                row = rows[index]
                name += "/" + row.name
            }
            compacted.append(Self(path: row.path, name: name, depth: row.depth - hiddenDepths.count, file: row.file))
            index += 1
        }
        return compacted
    }

    static func visible(_ index: [Self], filter: String, collapsed: Set<String>, hiding viewed: [String: Bool] = [:]) -> [Self] {
        let matching = filter.isEmpty && viewed.isEmpty ? index : matchingRows(index, filter: filter, hiding: viewed)
        guard filter.isEmpty, !collapsed.isEmpty else { return matching }
        var hiddenDepth: Int?
        return matching.filter { row in
            if let hiddenDepth, row.depth > hiddenDepth { return false }
            hiddenDepth = row.file == nil && collapsed.contains(row.path) ? row.depth : nil
            return true
        }
    }

    private static func matchingRows(_ index: [Self], filter: String, hiding viewed: [String: Bool]) -> [Self] {
        var result: [Self] = []
        var parents: [Self] = []
        var emitted = Set<String>()
        for row in index {
            while let parent = parents.last, parent.depth >= row.depth { parents.removeLast() }
            if row.file == nil { parents.append(row) }
            else if viewed[row.path] != true && (filter.isEmpty || row.path.localizedCaseInsensitiveContains(filter)) {
                for parent in parents where emitted.insert(parent.path).inserted { result.append(parent) }
                result.append(row)
            }
        }
        return result
    }
}
