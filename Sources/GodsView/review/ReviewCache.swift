import Foundation
import GitHubCore

/// Immutable data prepared off the UI thread, shared by the tree, quick-open and diff list.
final class ReviewSnapshot: Sendable {
    let files: [ChangedFile]
    let lines: [[PatchLine]]
    let indices: [String: Int]
    let tree: [FileTreeRow]
    let additions: Int
    let deletions: Int
    /// For each patch line, an upper bound on its code width in monospaced columns. Most
    /// lines fit the pane, so row heights skip Core Text unless a line might wrap.
    let columns: [[Int]]
    /// Changed words in paired removed/added lines, keyed by line index (code-relative UTF-16).
    let emphasis: [[Int: [NSRange]]]
    /// The "N unmodified lines" label for each hunk row, keyed by line index.
    let separators: [[Int: String]]
    /// Each file sizes its gutter using the largest line number in its patch.
    let lineDigits: [Int]
    let cost: Int
    /// The section of each file, parallel to `files`. Nil when files keep their folder order.
    let groups: [FileGroup]?

    init(_ files: [ChangedFile]) {
        self.files = files
        groups = nil
        var lookup: [String: Int] = [:]
        var bytes = 0
        var digits: [Int] = []
        lines = files.enumerated().map { i, file in
            lookup[file.filename] = i
            // Assets show a preview card instead of patch lines.
            let lines = file.asset != nil ? [] : file.patch.flatMap { $0.isEmpty ? nil : PatchLine.parse($0) } ?? []
            var largest = 0
            for line in lines {
                largest = max(largest, line.old ?? 0, line.new ?? 0)
                bytes += 104 + 2 * line.text.utf8.count
            }
            digits.append(CodeTheme.digits(for: largest))
            return lines
        }
        columns = lines.map { $0.map(\.columnBound) }
        emphasis = lines.map(WordDiff.emphasis)
        separators = lines.map(PatchLine.separatorTitles)
        indices = lookup
        lineDigits = digits
        cost = bytes + files.count * 384
        tree = FileTreeRow.compactFolders(FileTreeRow.index(files))
        additions = files.reduce(0) { $0 + $1.additions }
        deletions = files.reduce(0) { $0 + $1.deletions }
    }

    /// Reorders an already-parsed diff into sections, lowest rank first, without parsing it
    /// again. Inside a section, files keep the folder tree's order, and the tree gains one
    /// header row per section.
    func grouped(by assign: (String) -> FileGroup) -> ReviewSnapshot {
        var position: [String: Int] = [:]
        for row in tree where row.file != nil { position[row.path] = position.count }
        let assigned = files.map { assign($0.filename) }
        let order = files.indices.sorted { a, b in
            let first = assigned[a], second = assigned[b]
            if first.rank != second.rank { return first.rank < second.rank }
            if first.id != second.id { return first.id < second.id }
            return position[files[a].filename, default: a] < position[files[b].filename, default: b]
        }
        var rows: [FileTreeRow] = []
        var start = 0
        while start < order.count {
            let group = assigned[order[start]]
            var end = start
            while end < order.count, assigned[order[end]] == group { end += 1 }
            let members = order[start..<end].map { files[$0] }
            let section = FileSection(group: group, paths: members.map(\.filename),
                                      additions: members.reduce(0) { $0 + $1.additions },
                                      deletions: members.reduce(0) { $0 + $1.deletions })
            rows.append(FileTreeRow(path: section.key, name: group.title, depth: 0, file: nil, section: section))
            rows += FileTreeRow.compactFolders(FileTreeRow.index(members)).map {
                FileTreeRow(path: $0.path, name: $0.name, depth: $0.depth + 1, file: $0.file)
            }
            start = end
        }
        return ReviewSnapshot(reordering: self, order: order, groups: order.map { assigned[$0] }, tree: rows)
    }

    private init(reordering base: ReviewSnapshot, order: [Int], groups: [FileGroup], tree: [FileTreeRow]) {
        files = order.map { base.files[$0] }
        lines = order.map { base.lines[$0] }
        columns = order.map { base.columns[$0] }
        emphasis = order.map { base.emphasis[$0] }
        separators = order.map { base.separators[$0] }
        lineDigits = order.map { base.lineDigits[$0] }
        indices = Dictionary(files.enumerated().map { ($1.filename, $0) }, uniquingKeysWith: { _, last in last })
        self.groups = groups
        self.tree = tree
        additions = base.additions
        deletions = base.deletions
        cost = base.cost
    }

    /// The section that holds `path`, when the files are grouped.
    func group(of path: String) -> FileGroup? {
        guard let groups, let index = indices[path] else { return nil }
        return groups[index]
    }
}

/// Coalesce simultaneous requests. Failed loads are immediately eligible for retry.
private actor ReviewValues<Value: Sendable> {
    private final class Box { let value: Value; init(_ value: Value) { self.value = value } }
    private let cached = NSCache<NSString, Box>()
    private var pending: [String: Task<Value, Error>] = [:]
    init(bytes: Int, count: Int) {
        cached.totalCostLimit = bytes
        cached.countLimit = count
    }
    func replace(_ value: Value, key: String, cost: Int, persist: @Sendable () -> Void) {
        cached.setObject(Box(value), forKey: key as NSString, cost: cost)
        persist()
    }

    func value(_ key: String, cost: @Sendable (Value) -> Int,
               load: @escaping @Sendable () async throws -> Value) async throws -> Value {
        if let value = cached.object(forKey: key as NSString) { return value.value }
        if let task = pending[key] { return try await task.value }
        let task = Task { try await load() }
        pending[key] = task
        defer { pending[key] = nil }
        let result = try await task.value
        cached.setObject(Box(result), forKey: key as NSString, cost: cost(result))
        return result
    }
}

final class ReviewCache: Sendable {
    private let disk: WorkspaceDisk?
    init(disk: WorkspaceDisk? = nil) { self.disk = disk }

    @MainActor private let viewedByPR: NSCache<NSString, ViewedFiles> = {
        let cache = NSCache<NSString, ViewedFiles>()
        cache.countLimit = 64
        return cache
    }()

    @MainActor func viewed(on item: InboxItem) -> ViewedFiles {
        let key = item.id as NSString
        if let cached = viewedByPR.object(forKey: key) { return cached }
        let state = ViewedFiles()
        viewedByPR.setObject(state, forKey: key)
        return state
    }

    private let diffs = ReviewValues<ReviewSnapshot>(bytes: 96 << 20, count: 24)
    private let histories = ReviewValues<[ReviewCommit]>(bytes: 4 << 20, count: 64)
    private let blobs = ReviewValues<String>(bytes: 32 << 20, count: 100)

    func diff(_ item: InboxItem, commit: String?, client: GitHubClient) async throws -> ReviewSnapshot {
        let key = item.id + "/" + (commit ?? item.pr.diffRevision)
        return try await diffs.value(key, cost: { $0.cost }) {
            if let saved = self.disk?.files(for: key) { return ReviewSnapshot(saved) }
            let files = try await client.files(on: item, commit: commit)
            self.disk?.store(files, for: key)
            return ReviewSnapshot(files)
        }
    }

    func remember(_ snapshot: ReviewSnapshot, item: InboxItem, commit: String?) async {
        let key = item.id + "/" + (commit ?? item.pr.diffRevision)
        await diffs.replace(snapshot, key: key, cost: snapshot.cost) {
            self.disk?.store(snapshot.files, for: key)
        }
    }

    func history(_ item: InboxItem, client: GitHubClient) async throws -> [ReviewCommit] {
        try await histories.value(item.id + "/" + item.pr.diffRevision, cost: { $0.count * 256 }) {
            try await client.commits(on: item)
        }
    }

    private let recovered = ReviewValues<String>(bytes: 32 << 20, count: 50)
    func patch(_ file: ChangedFile, item: InboxItem, commit: String?, client: GitHubClient) async throws -> String {
        let key = [item.id, commit ?? item.pr.diffRevision, file.sha, file.filename].joined(separator: "/")
        return try await recovered.value(key, cost: { $0.utf8.count }) {
            try await client.recoverPatch(for: file, on: item, commit: commit)
        }
    }

    private let assets = ReviewValues<AssetVersions>(bytes: 64 << 20, count: 60)
    /// Both versions of a binary asset, for its preview card.
    func asset(_ file: ChangedFile, item: InboxItem, commit: String?, client: GitHubClient) async throws -> AssetVersions {
        let key = [item.id, commit ?? item.pr.diffRevision, file.sha, file.filename].joined(separator: "/")
        return try await assets.value(key, cost: { $0.cost }) {
            async let before = client.previousContents(of: file, on: item, commit: commit)
            async let after: Data? = file.status == "removed" ? nil : client.blobData(of: file, on: item)
            return AssetVersions(before: try await before, after: try await after)
        }
    }

    func source(_ file: ChangedFile, item: InboxItem, client: GitHubClient) async throws -> String {
        try await blobs.value(item.account + "/" + item.pr.repository.nameWithOwner + "/" + file.sha, cost: { $0.utf8.count }) {
            try await client.source(of: file, on: item)
        }
    }
}
