import Foundation
import GitHubCore

/// One line that mentions the searched name.
struct ReferenceMatch: Identifiable, Hashable, Sendable {
    let path: String
    let line: Int
    let text: String
    /// The line looks like it declares the name (`func name`, `class Name`, `const name =` …).
    let isDefinition: Bool
    var id: String { path + ":" + String(line) }
}

struct ReferenceResults: Sendable {
    let definitions: [ReferenceMatch]
    let references: [ReferenceMatch]
    /// True when the search stopped at `ReferenceScanner.limit` matches.
    let truncated: Bool
    var count: Int { definitions.count + references.count }
}

/// Text search for whole-word uses of a name across a checked-out repository. Like GitHub's
/// search-based code navigation, it does not parse code: it finds the word, and spots
/// declarations with a few patterns shared by common languages.
enum ReferenceScanner {
    static let limit = 2000
    /// Larger files are usually generated or vendored and only add noise.
    static let largestFile = 1 << 20
    private static let skippedFolders: Set<String> = [".git", "node_modules", "vendor", "Pods", "dist", "build", ".build", "DerivedData"]
    private static let skippedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "ico", "pdf", "zip", "gz", "jar", "woff", "woff2", "ttf", "otf",
        "mp3", "mp4", "mov", "wav", "lock", "map", "svg",
    ]

    static func isIdentifier(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, name.utf8.count <= 128 else { return false }
        let start = CharacterSet.letters.union(CharacterSet(charactersIn: "_$"))
        let rest = start.union(.decimalDigits)
        return start.contains(first) && name.unicodeScalars.allSatisfy { rest.contains($0) }
    }

    static func scan(root: URL, name: String) -> ReferenceResults {
        guard isIdentifier(name) else { return ReferenceResults(definitions: [], references: [], truncated: false) }
        let needle = Array(name.utf8)
        let declaration = try? NSRegularExpression(pattern:
            #"\b(?:func|function|def|class|struct|enum|protocol|interface|type|typealias|const|let|var|val|fn|trait|impl|module|object|extension)\s+"#
            + NSRegularExpression.escapedPattern(for: name) + #"(?![\w$])"#)
        var definitions: [ReferenceMatch] = [], references: [ReferenceMatch] = []
        var truncated = false
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
            return ReferenceResults(definitions: [], references: [], truncated: false)
        }
        let base = root.standardizedFileURL.path + "/"
        for case let url as URL in walker {
            if Task.isCancelled { break }
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isDirectory == true {
                if skippedFolders.contains(url.lastPathComponent) { walker.skipDescendants() }
                continue
            }
            // Symbolic links are not regular files here, so nothing outside the checkout is read.
            guard values.isRegularFile == true, (values.fileSize ?? 0) <= largestFile else { continue }
            let lower = url.lastPathComponent.lowercased()
            if skippedExtensions.contains(url.pathExtension.lowercased()) || lower.hasSuffix(".min.js") { continue }
            guard let data = try? Data(contentsOf: url), !data.prefix(8192).contains(0) else { continue }
            let path = String(url.standardizedFileURL.path.dropFirst(base.count))
            for (line, text) in lines(in: data, containing: needle) {
                let declares = declaration.map {
                    $0.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
                } ?? false
                let match = ReferenceMatch(path: path, line: line, text: text, isDefinition: declares)
                if declares { definitions.append(match) } else { references.append(match) }
                if definitions.count + references.count >= limit { truncated = true; break }
            }
            if truncated { break }
        }
        let order: (ReferenceMatch, ReferenceMatch) -> Bool = { ($0.path, $0.line) < ($1.path, $1.line) }
        return ReferenceResults(definitions: definitions.sorted(by: order), references: references.sorted(by: order), truncated: truncated)
    }

    /// Lines (1-based number, text) holding `needle` as a whole word: the bytes around it are
    /// not letters, digits, `_` or `$`.
    static func lines(in data: Data, containing needle: [UInt8]) -> [(Int, String)] {
        guard !needle.isEmpty else { return [] }
        return data.withUnsafeBytes { raw -> [(Int, String)] in
            let bytes = raw.bindMemory(to: UInt8.self)
            let count = bytes.count, size = needle.count
            func word(_ byte: UInt8) -> Bool {
                (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
                    || byte == 95 || byte == 36 || byte >= 0x80
            }
            var found: [(Int, String)] = []
            var line = 1, lineStart = 0, lastReported = 0
            var index = 0
            while index + size <= count {
                let byte = bytes[index]
                if byte == 10 { line += 1; lineStart = index + 1; index += 1; continue }
                if byte == needle[0], line != lastReported,
                   index == 0 || !word(bytes[index - 1]),
                   index + size == count || !word(bytes[index + size]) {
                    var same = true
                    for offset in 1..<size where bytes[index + offset] != needle[offset] { same = false; break }
                    if same {
                        var end = index
                        while end < count, bytes[end] != 10 { end += 1 }
                        let slice = UnsafeBufferPointer(rebasing: bytes[lineStart..<min(end, lineStart + 400)])
                        let text = String(decoding: slice, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                        found.append((line, text.replacingOccurrences(of: "\t", with: "  ")))
                        lastReported = line
                    }
                }
                index += 1
            }
            return found
        }
    }
}

struct CheckoutError: LocalizedError {
    var errorDescription: String? { "Couldn’t unpack the repository download." }
}

/// Each pull request's head commit is downloaded once, as GitHub's tarball, and unpacked under
/// Caches. The newest few checkouts are kept; older ones are removed.
actor RepositoryCheckouts {
    static let shared = RepositoryCheckouts()
    static let kept = 6
    private var pending: [String: Task<URL, Error>] = [:]

    private var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GodsView/Repositories", isDirectory: true)
    }

    func folder(repository: String, commit: String, account: String, client: GitHubClient) async throws -> URL {
        let name = (repository + "@" + commit).replacingOccurrences(of: "/", with: "__")
        let target = directory.appendingPathComponent(name, isDirectory: true)
        let marker = target.appendingPathComponent(".godsview-complete")
        if FileManager.default.fileExists(atPath: marker.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
            return target.appendingPathComponent("source", isDirectory: true)
        }
        if let task = pending[name] { return try await task.value }
        let root = directory
        let task = Task<URL, Error> {
            let archive = try await client.tarball(of: repository, ref: commit, as: account)
            try Task.checkCancellation()
            return try Self.unpack(archive, into: target, marker: marker, root: root)
        }
        pending[name] = task
        defer { pending[name] = nil }
        return try await task.value
    }

    private static func unpack(_ archive: Data, into target: URL, marker: URL, root: URL) throws -> URL {
        let files = FileManager.default
        try? files.removeItem(at: target)
        let source = target.appendingPathComponent("source", isDirectory: true)
        try files.createDirectory(at: source, withIntermediateDirectories: true)
        let file = target.appendingPathComponent("archive.tar.gz")
        try archive.write(to: file)
        defer { try? files.removeItem(at: file) }
        // GitHub wraps the files in one "owner-repo-sha/" folder; drop it. bsdtar refuses
        // absolute paths and ".." entries by default.
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", file.path, "-C", source.path, "--strip-components", "1"]
        tar.standardOutput = FileHandle.nullDevice
        tar.standardError = FileHandle.nullDevice
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else {
            try? files.removeItem(at: target)
            throw CheckoutError()
        }
        files.createFile(atPath: marker.path, contents: Data())
        prune(root, keeping: target)
        return source
    }

    private static func prune(_ root: URL, keeping current: URL) {
        let files = FileManager.default
        guard let entries = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let dated = entries.map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        for (url, _) in dated.sorted(by: { $0.1 > $1.1 }).dropFirst(kept) where url.standardizedFileURL != current.standardizedFileURL {
            try? files.removeItem(at: url)
        }
    }
}

/// The references panel's search: which name, and how far along it is.
@MainActor @Observable
final class ReferenceSearch {
    enum Phase {
        case downloading
        case searching
        case done(ReferenceResults)
        case failed(String)
    }

    let name: String
    let repository: String
    let commit: String
    private(set) var phase = Phase.downloading
    private var task: Task<Void, Never>?
    private var account: String?
    private var client: GitHubClient?

    init(name: String, repository: String, commit: String, results: ReferenceResults? = nil) {
        self.name = name
        self.repository = repository
        self.commit = commit
        if let results { phase = .done(results) }
    }

    func retry() {
        if let account, let client { start(account: account, client: client) }
    }

    func start(account: String, client: GitHubClient) {
        self.account = account
        self.client = client
        task?.cancel()
        phase = .downloading
        let name = name, repository = repository, commit = commit
        task = Task { [weak self] in
            do {
                let root = try await RepositoryCheckouts.shared.folder(repository: repository, commit: commit,
                                                                       account: account, client: client)
                guard !Task.isCancelled else { return }
                self?.phase = .searching
                let results = await Task.detached(priority: .userInitiated) { ReferenceScanner.scan(root: root, name: name) }.value
                guard !Task.isCancelled else { return }
                self?.phase = .done(results)
            } catch {
                guard !Task.isCancelled else { return }
                self?.phase = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() { task?.cancel() }

    /// The searched project's folder, when it is on this Mac.
    var folder: String? { repository.hasPrefix("/") ? repository : nil }
    var title: String { folder.map { ($0 as NSString).lastPathComponent } ?? repository }

    /// The page for a line on GitHub, at the commit that was searched, or the file on this Mac.
    func url(for match: ReferenceMatch) -> URL? {
        if let folder { return URL(fileURLWithPath: folder).appending(path: match.path) }
        let path = match.path.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        return URL(string: "https://github.com/\(repository)/blob/\(commit)/\(path)#L\(match.line)")
    }
}
