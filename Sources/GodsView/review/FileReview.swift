import Foundation
import GitHubCore
import Observation

struct FileCommentTarget: Identifiable {
    let id = UUID()
    let path: String
    let commit: String
    let range: ReviewLineRange?

    var description: String {
        guard let range else { return path }
        let start = range.lines.lowerBound, end = range.lines.upperBound
        return "\(path) · \(range.side == .left ? "old" : "new") \(start == end ? "line \(end)" : "lines \(start)–\(end)")"
    }
}

extension PatchLine {
    /// A GitHub review range belongs to one side of one continuous diff hunk.
    static func commentRange(_ lines: ArraySlice<PatchLine>, on preferredSide: ReviewLineRange.Side? = nil) -> ReviewLineRange? {
        guard !lines.isEmpty else { return nil }
        let side = preferredSide ?? (lines.contains { $0.kind == .deletion } ? .left : .right)
        var first: Int?, last: Int?
        for line in lines {
            guard let number = side == .left ? line.old : line.new,
                  last.map({ $0 + 1 == number }) ?? true else { return nil }
            if first == nil { first = number }
            last = number
        }
        guard let first, let last else { return nil }
        return ReviewLineRange(side: side, lines: first...last)
    }
}

@MainActor @Observable
final class ViewedFiles {
    private(set) var files: [String: Bool] = [:]
    private(set) var pending: Set<String> = []
    private(set) var error: String?
    private(set) var version = 0
    @ObservationIgnored private var loadID = UUID()
    @ObservationIgnored private var edits: [String: Int] = [:]

    /// The version (blob) of each local file. A tick only counts for the version it was made on,
    /// so a file that changes again needs another look.
    @ObservationIgnored private var versions: [String: String] = [:]
    @ObservationIgnored private var localKey: String?

    func show(_ changed: [ChangedFile], in local: LocalDiff) {
        let key = "localViewed." + local.folder
        let seen = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        localKey = key
        versions = Dictionary(changed.map { ($0.filename, $0.sha) }, uniquingKeysWith: { $1 })
        files = versions.reduce(into: [:]) { $0[$1.key] = seen[$1.key] == $1.value }
        version += 1
    }

    private func saveLocal() {
        guard let localKey else { return }
        UserDefaults.standard.set(versions.filter { files[$0.key] == true }, forKey: localKey)
    }

    func refresh(_ item: InboxItem, client: GitHubClient) async {
        guard item.local == nil else { return }
        let request = UUID(), start = version, alreadyPending = pending
        loadID = request
        do {
            var fetched = try await client.viewedFiles(on: item)
            guard loadID == request, !Task.isCancelled else { return }
            for (path, change) in edits where change > start || alreadyPending.contains(path) || pending.contains(path) {
                fetched[path] = files[path]
            }
            files = fetched
            if version == start && alreadyPending.isEmpty { error = nil }
            version += 1
        } catch {
            if loadID == request && !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    func set(_ viewed: Bool, paths: [String], item: InboxItem, client: GitHubClient) -> [String] {
        let changed = paths.filter { files[$0] == !viewed && !pending.contains($0) }
        guard !changed.isEmpty else { return [] }
        if item.local != nil {
            for path in changed { files[path] = viewed }
            version += 1
            saveLocal()
            return changed
        }
        if pending.isEmpty { error = nil }
        pending.formUnion(changed)
        version += 1
        for path in changed {
            files[path] = viewed
            edits[path] = version
        }
        Task {
            for path in changed {
                do { try await client.setViewed(viewed, path: path, on: item) }
                catch {
                    files[path] = !viewed
                    self.error = "\(path): \(error.localizedDescription)"
                }
                pending.remove(path)
                version += 1
                edits[path] = version
            }
        }
        return changed
    }
}
