import CryptoKit
import Foundation

/// Marks a review of a folder on this Mac instead of a pull request on GitHub.
public struct LocalDiff: Codable, Sendable, Hashable {
    /// Stands in for a GitHub login, so a local review never borrows an account.
    public static let account = "local"

    /// The top folder of the working copy.
    public let folder: String
    /// The branch being read: the one checked out now (a short commit ID when HEAD is detached), or `head`.
    public let branch: String
    /// The chosen branch as a full ref name. Nil reads the files as they are now.
    public var head: String?
    /// The branch the work is compared with, as a full ref name.
    public let base: String

    public var name: String { (folder as NSString).lastPathComponent }
    public var baseTitle: String { LocalBranch.title(base) }
}

public struct LocalBranch: Sendable, Hashable, Identifiable {
    public var id: String { ref }
    /// The full ref name, so a local `origin/main` never hides the remote one.
    public let ref: String
    public let updatedAt: Date?
    public let current: Bool
    public var title: String { Self.title(ref) }
    public var remote: Bool { ref.hasPrefix("refs/remotes/") }

    static func title(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/"] where ref.hasPrefix(prefix) { return String(ref.dropFirst(prefix.count)) }
        return ref
    }
}

/// Reads a working copy with `git`. The repository itself is never written to: the current
/// files are recorded as a commit in a private object folder that borrows the repository's
/// objects. Every later read uses that commit, so a review stays consistent while files change.
public struct LocalRepository: Sendable {
    public let folder: String
    private let store: URL

    public static var defaultStore: URL { URL.cachesDirectory.appending(path: "GodsView/LocalSnapshots") }

    public init(folder: String, store: URL = LocalRepository.defaultStore) {
        self.folder = folder
        let key = SHA256.hash(data: Data(folder.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        self.store = store.appending(path: key)
    }

    /// The working copy that contains `path`.
    public static func containing(_ path: String, store: URL = LocalRepository.defaultStore) async throws -> LocalRepository {
        do {
            let root = try await LocalRepository(folder: path, store: store).text(["rev-parse", "--show-toplevel"])
            return LocalRepository(folder: root, store: store)
        } catch {
            guard FileManager.default.fileExists(atPath: path) else { throw CLIError("This folder no longer exists: \(path)") }
            throw CLIError("This folder isn’t a Git project. " + error.localizedDescription)
        }
    }

    // MARK: Branches

    /// Local and remote branches, most recently updated first.
    public func branches() async throws -> [LocalBranch] {
        let current = try? await text(["symbolic-ref", "--quiet", "HEAD"])
        let output = try await text(["for-each-ref", "--sort=-committerdate", "--format=%(refname)%09%(committerdate:unix)%09%(symref)",
                                     "refs/heads", "refs/remotes"])
        return output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            // A symbolic ref such as origin/HEAD only repeats another branch.
            guard fields.count == 3, fields[2].isEmpty else { return nil }
            return LocalBranch(ref: String(fields[0]), updatedAt: TimeInterval(fields[1]).map(Date.init(timeIntervalSince1970:)),
                               current: String(fields[0]) == current)
        }
    }

    /// The branch to compare with until one is chosen: the remote's default, then main or master.
    private func defaultBase() async throws -> String {
        if let ref = try? await text(["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"]), await exists(ref) { return ref }
        for ref in ["refs/remotes/origin/main", "refs/remotes/origin/master", "refs/heads/main", "refs/heads/master"] where await exists(ref) {
            return ref
        }
        return try await text(["symbolic-ref", "--quiet", "HEAD"])
    }

    private func exists(_ ref: String) async -> Bool {
        (try? await run(["rev-parse", "--verify", "--quiet", ref + "^{commit}"])) != nil
    }

    // MARK: Snapshot

    /// Describes `branch` as a review against `base`, using its last commit. The working copy
    /// plays no part, so any branch can be read without checking it out.
    public func review(of branch: String, comparedWith base: String?) async throws -> InboxItem {
        guard await exists(branch) else { throw CLIError("The branch \(LocalBranch.title(branch)) no longer exists.") }
        let head = try await text(["rev-parse", branch + "^{commit}"])
        let (ref, start) = try await comparison(with: base, head: head)
        return item(LocalDiff(folder: folder, branch: LocalBranch.title(branch), head: branch, base: ref), from: start, to: head)
    }

    /// Records the files as they are now, including new files Git does not ignore, and describes
    /// them as a review against `base`. Like a pull request, the comparison starts where the
    /// branch left `base`, so newer work on `base` does not show up as changes.
    public func snapshot(comparedWith base: String?) async throws -> InboxItem {
        guard let head = try? await text(["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]) else {
            throw CLIError("This project has no commits yet, so there is nothing to compare with.")
        }
        let (ref, start) = try await comparison(with: base, head: head)
        let branch = (try? await text(["symbolic-ref", "--quiet", "--short", "HEAD"])) ?? String(head.prefix(7))
        return item(LocalDiff(folder: folder, branch: branch, base: ref), from: start, to: try await record(head: head))
    }

    /// The branch to compare with, and the commit where `head` left it.
    private func comparison(with base: String?, head: String) async throws -> (ref: String, start: String) {
        var ref = base ?? ""
        if ref.isEmpty { ref = try await defaultBase() }
        else if await !exists(ref) { ref = try await defaultBase() }
        if let shared = try? await text(["merge-base", ref, head]) { return (ref, shared) }
        // Branches with no shared history are compared directly.
        return (ref, try await text(["rev-parse", ref + "^{commit}"]))
    }

    private func item(_ local: LocalDiff, from start: String, to commit: String) -> InboxItem {
        let branch = local.branch
        let pr = PullRequest(id: folder, number: 0, title: branch, url: URL(fileURLWithPath: folder),
                             repository: .init(nameWithOwner: local.name), author: nil, updatedAt: .now, createdAt: nil,
                             state: nil, isDraft: false, reviewDecision: nil, headRefOid: commit, baseRefOid: start,
                             headRefName: branch, baseRefName: local.baseTitle, body: nil, bodyText: "", additions: 0,
                             deletions: 0, changedFiles: 0, labels: .init(nodes: []), reviewRequests: nil)
        return InboxItem(account: LocalDiff.account, pr: pr, queues: [], local: local)
    }

    /// Stages everything in a copy of the index and commits it to the private object folder.
    /// The commit's dates are fixed, so unchanged files always give the same commit ID.
    private func record(head: String) async throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: objects, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        prune()
        let index = store.appending(path: "index-" + UUID().uuidString)
        defer { try? fm.removeItem(at: index) }
        let original = try await text(["rev-parse", "--path-format=absolute", "--git-path", "index"])
        if fm.fileExists(atPath: original) { try fm.copyItem(atPath: original, toPath: index.path) }
        let staging = ["GIT_INDEX_FILE": index.path]
        _ = try await run(["add", "--all"], environment: staging)
        let tree = try await text(["write-tree"], environment: staging)
        let date = "1970-01-01T00:00:00Z"
        return try await text(["commit-tree", tree, "-p", head, "-m", "Work in progress"], environment: [
            "GIT_AUTHOR_NAME": "GodsView", "GIT_AUTHOR_EMAIL": "", "GIT_AUTHOR_DATE": date,
            "GIT_COMMITTER_NAME": "GodsView", "GIT_COMMITTER_EMAIL": "", "GIT_COMMITTER_DATE": date,
        ])
    }

    /// Git refreshes the date of every object a new snapshot reuses, so old ones are unused.
    private func prune() {
        let limit = Date.now.addingTimeInterval(-2 * 24 * 60 * 60)
        guard let files = FileManager.default.enumerator(at: objects, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return }
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true, let date = values.contentModificationDate, date < limit else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: Reading a snapshot

    /// A patch this large is left out until asked for, as GitHub does.
    static let largestPatch = 1 << 20

    func files(on item: InboxItem, commit: String?) async throws -> [ChangedFile] {
        guard let base = item.pr.baseRefOid, let head = item.pr.headRefOid else { return [] }
        let from: String
        if let commit { from = try await parent(of: commit) } else { from = base }
        let common = ["diff-tree", "-r", "-M", "--no-ext-diff", "--no-textconv", "--no-color"], range = [from, commit ?? head]
        async let raw = run(common + ["--raw", "-z", "--no-abbrev"] + range)
        async let counts = run(common + ["--numstat", "-z"] + range)
        async let patches = run(common + ["-p"] + range)
        return try await Self.changes(raw: raw, counts: counts, patches: patches)
    }

    /// The commit before `commit`, or an empty tree for the first one.
    func parent(of commit: String) async throws -> String {
        if let parent = try? await text(["rev-parse", "--verify", "--quiet", commit + "^"]) { return parent }
        return try await text(["hash-object", "-t", "tree", "/dev/null"])
    }

    /// Commits made since the branch left the base, oldest first like GitHub's list.
    /// The recorded working copy is not one of them.
    func commits(on item: InboxItem) async throws -> [ReviewCommit] {
        guard let base = item.pr.baseRefOid, let head = item.pr.headRefOid else { return [] }
        let output = try await run(["log", "-z", "--reverse", "--format=%H%x1f%ct%x1f%an%x1f%s", item.local?.head == nil ? "\(base)..\(head)^" : "\(base)..\(head)"])
        return output.split(separator: 0).compactMap { entry in
            let fields = String(decoding: entry, as: UTF8.self).split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4 else { return nil }
            return ReviewCommit(oid: String(fields[0]), messageHeadline: String(fields[3]),
                                committedDate: TimeInterval(fields[1]).map(Date.init(timeIntervalSince1970:)),
                                author: .init(user: .init(login: String(fields[2]), avatarUrl: nil)))
        }
    }

    func blob(_ sha: String) async throws -> Data { try await run(["cat-file", "blob", sha]) }
    func contents(of path: String, at revision: String) async throws -> Data { try await run(["cat-file", "blob", revision + ":" + path]) }
    func archive(_ revision: String) async throws -> Data {
        try await run(["archive", "--format=tar.gz", "--prefix=source/", revision])
    }

    static func changes(raw: Data, counts: Data, patches: Data) throws -> [ChangedFile] {
        var totals: [String: (Int, Int)] = [:]
        var fields = counts.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }[...]
        while let row = fields.popFirst(), !row.isEmpty {
            let parts = row.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { throw CLIError("Couldn’t read Git’s change counts.") }
            var path = String(parts[2])
            // A rename leaves the path empty and lists the old and new paths next.
            if path.isEmpty { _ = fields.popFirst(); path = fields.popFirst() ?? "" }
            totals[path] = (Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
        }

        var sections = split(patches)[...]
        var entries = raw.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }[...]
        var files: [ChangedFile] = []
        while let entry = entries.popFirst() {
            // ":oldmode newmode oldsha newsha status"
            let parts = entry.split(separator: " ")
            guard parts.count == 5, let kind = parts[4].first, let first = entries.popFirst() else {
                throw CLIError("Couldn’t read Git’s list of changed files.")
            }
            let moved = kind == "R" || kind == "C"
            let path = moved ? entries.popFirst() ?? first : first
            var patch = sections.popFirst().flatMap(body)
            // A file that became a link (or the reverse) is written as a removal and an addition.
            if kind == "T" { patch = [patch, sections.popFirst().flatMap(body)].compactMap { $0 }.joined(separator: "\n") }
            let status = switch kind {
            case "A": "added"
            case "D": "removed"
            case "R": "renamed"
            case "C": "copied"
            case "T": "changed"
            default: "modified"
            }
            files.append(ChangedFile(filename: path, previousFilename: moved ? first : nil, status: status,
                                     sha: String(kind == "D" ? parts[2] : parts[3]), additions: totals[path]?.0 ?? 0,
                                     deletions: totals[path]?.1 ?? 0, patch: patch))
        }
        return files
    }

    /// One piece per file. Lines inside a patch start with a space, "+", "-", "@" or "\", so
    /// "diff --git" at the start of a line is always a new file.
    private static func split(_ patches: Data) -> [Data] {
        let marker = Data("diff --git ".utf8), next = Data("\ndiff --git ".utf8)
        guard var start = patches.range(of: marker)?.lowerBound else { return [] }
        var result: [Data] = []
        while let found = patches.range(of: next, in: start..<patches.endIndex) {
            result.append(patches[start..<found.lowerBound])
            start = found.lowerBound + 1
        }
        result.append(patches[start...])
        return result
    }

    /// The hunks, without the file header or the last line break, as GitHub sends them.
    private static func body(_ section: Data) -> String? {
        guard let hunk = section.range(of: Data("\n@@ ".utf8)), section.endIndex - hunk.lowerBound <= largestPatch else { return nil }
        var end = section.endIndex
        if section.last == 10 { end -= 1 }
        return String(decoding: section[(hunk.lowerBound + 1)..<end], as: UTF8.self)
    }

    // MARK: Running git

    private var objects: URL { store.appending(path: "objects") }

    private func text(_ arguments: [String], environment: [String: String] = [:]) async throws -> String {
        String(decoding: try await run(arguments, environment: environment), as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    private func run(_ arguments: [String], environment extra: [String: String] = [:]) async throws -> Data {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        let path = (environment["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin"
        guard let git = path.split(separator: ":").map({ String($0) + "/git" })
            .first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw CLIError("Install Git to compare local work.")
        }
        environment["PATH"] = path
        environment["LC_ALL"] = "C"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        if FileManager.default.fileExists(atPath: objects.path) {
            // New objects go to the private folder; the repository's own are only read.
            let shared = try await LocalCommand.run(URL(fileURLWithPath: git),
                arguments: ["-C", folder, "rev-parse", "--path-format=absolute", "--git-path", "objects"], environment: environment)
            let quoted = String(decoding: shared, as: UTF8.self).trimmingCharacters(in: .newlines)
                .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            environment["GIT_OBJECT_DIRECTORY"] = objects.path
            environment["GIT_ALTERNATE_OBJECT_DIRECTORIES"] = "\"\(quoted)\""
        }
        environment.merge(extra) { $1 }
        // Hooks and file monitors belong to the person's own Git commands.
        let options = ["-C", folder, "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "log.showSignature=false"]
        return try await LocalCommand.run(URL(fileURLWithPath: git), arguments: options + arguments, environment: environment)
    }
}

extension InboxItem {
    var repositoryOnDisk: LocalRepository? { local.map { LocalRepository(folder: $0.folder) } }
}
