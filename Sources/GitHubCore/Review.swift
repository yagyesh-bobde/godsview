import Foundation

public struct ChangedFile: Codable, Identifiable, Sendable, Hashable {
    public var id: String { filename }
    public let filename: String
    public let previousFilename: String?
    public let status: String
    public let sha: String
    public let additions: Int
    public let deletions: Int
    public let patch: String?

    enum CodingKeys: String, CodingKey {
        case filename, status, sha, additions, deletions, patch
        case previousFilename = "previous_filename"
    }
}

public struct ReviewCommit: Decodable, Identifiable, Sendable, Hashable {
    public struct Author: Decodable, Sendable, Hashable {
        public let user: PullRequest.Author?
    }
    public var id: String { oid }
    public let oid: String
    public let messageHeadline: String
    public let committedDate: Date?
    public let author: Author?
    public let additions: Int?
    public let deletions: Int?
    public var shortID: String { String(oid.prefix(7)) }

    init(oid: String, messageHeadline: String, committedDate: Date? = nil, author: Author? = nil, additions: Int? = nil, deletions: Int? = nil) {
        self.oid = oid
        self.messageHeadline = messageHeadline
        self.committedDate = committedDate
        self.author = author
        self.additions = additions
        self.deletions = deletions
    }
}

extension GitHubClient {
    public func files(on item: InboxItem, commit: String? = nil) async throws -> [ChangedFile] {
        if let local = item.repositoryOnDisk { return try await local.files(on: item, commit: commit) }
        let repo = "repos/" + item.pr.repository.nameWithOwner
        let endpoint = commit.map { "\(repo)/commits/\($0)" } ?? "\(repo)/pulls/\(item.pr.number)/files"
        let data = try await read(["--paginate", "--slurp", endpoint + "?per_page=100"], as: item.account)
        let decoder = JSONDecoder()
        if commit != nil {
            struct Page: Decodable { let files: [ChangedFile] }
            return try decoder.decode([Page].self, from: data).flatMap(\.files)
        }
        return try decoder.decode([[ChangedFile]].self, from: data).flatMap { $0 }
    }

    public func commits(on item: InboxItem) async throws -> [ReviewCommit] {
        if let local = item.repositoryOnDisk { return try await local.commits(on: item) }
        struct Entry: Decodable { let commit: ReviewCommit }
        struct Connection: Decodable { let nodes: [Entry] }
        struct Pull: Decodable { let commits: Connection }
        struct Payload: Decodable { let node: Pull }
        struct Page: Decodable { let data: Payload }
        let query = """
        query History($id: ID!, $endCursor: String) {
          node(id: $id) { ... on PullRequest {
            commits(first: 100, after: $endCursor) {
              nodes { commit { oid messageHeadline committedDate additions deletions author { user { login avatarUrl } } } }
              pageInfo { hasNextPage endCursor }
            }
          } }
        }
        """
        let data = try await read(["graphql", "--paginate", "--slurp", "-f", "query=" + query,
                                   "-f", "id=" + item.pr.id], as: item.account)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([Page].self, from: data).flatMap { $0.data.node.commits.nodes.map(\.commit) }
    }

    public func source(of file: ChangedFile, on item: InboxItem) async throws -> String {
        let data = try await blobData(of: file, on: item)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw CLIError("This blob contains binary or non-UTF-8 data.")
        }
        return text
    }
}

public struct ReviewLineRange: Equatable, Sendable {
    public enum Side: String, Sendable { case left = "LEFT", right = "RIGHT" }
    public let side: Side
    public let lines: ClosedRange<Int>

    public init?(side: Side, lines: ClosedRange<Int>) {
        guard lines.lowerBound > 0 else { return nil }
        self.side = side
        self.lines = lines
    }
}

extension GitHubClient {
    public func viewedFiles(on item: InboxItem) async throws -> [String: Bool] {
        struct File: Decodable { let path: String; let viewerViewedState: String }
        struct Files: Decodable { let nodes: [File] }
        struct Pull: Decodable { let files: Files }
        struct Payload: Decodable { let node: Pull }
        struct Page: Decodable { let data: Payload }
        let query = """
        query ViewedFiles($id: ID!, $endCursor: String) {
          node(id: $id) { ... on PullRequest {
            files(first: 100, after: $endCursor) {
              nodes { path viewerViewedState }
              pageInfo { hasNextPage endCursor }
            }
          } }
        }
        """
        let bytes = try await read(["graphql", "--paginate", "--slurp", "-f", "query=" + query,
                                    "-f", "id=" + item.pr.id], as: item.account)
        var result: [String: Bool] = [:]
        for page in try JSONDecoder().decode([Page].self, from: bytes) {
            for file in page.data.node.files.nodes { result[file.path] = file.viewerViewedState == "VIEWED" }
        }
        return result
    }

    public func setViewed(_ viewed: Bool, path: String, on item: InboxItem) async throws {
        let field = viewed ? "markFileAsViewed" : "unmarkFileAsViewed"
        let query = """
        mutation FileViewed($id: ID!, $path: String!) {
          \(field)(input: {pullRequestId: $id, path: $path}) { clientMutationId }
        }
        """
        _ = try await read(["graphql", "-f", "query=" + query, "-f", "id=" + item.pr.id,
                            "-f", "path=" + path], as: item.account)
    }
}

extension GitHubClient {
    /// The repository's files at `ref` as a gzipped tarball, read as the PR's account. For
    /// local work, `repository` is its folder.
    public func tarball(of repository: String, ref: String, as login: String) async throws -> Data {
        if login == LocalDiff.account { return try await LocalRepository(folder: repository).archive(ref) }
        return try await read(["repos/\(repository)/tarball/\(ref)"], as: login)
    }
}

public struct PullRequestCheck: Decodable, Sendable {
    public let name: String?
    public let context: String?
    public let status: String?
    public let state: String?
    public let conclusion: String?
    public let detailsUrl: URL?
    public let targetUrl: URL?
    public var title: String { name ?? context ?? "Check" }
    public var url: URL? { detailsUrl ?? targetUrl }
    public var result: String { conclusion ?? state ?? status ?? "PENDING" }
    public var passed: Bool { result == "SUCCESS" }
    public var failed: Bool { ["FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED"].contains(result) }
}

extension GitHubClient {
    public func checks(on item: InboxItem) async throws -> [PullRequestCheck] {
        struct Contexts: Decodable { let nodes: [PullRequestCheck] }
        struct Rollup: Decodable { let contexts: Contexts }
        struct Commit: Decodable { let statusCheckRollup: Rollup? }
        struct Entry: Decodable { let commit: Commit }
        struct Commits: Decodable { let nodes: [Entry] }
        struct Pull: Decodable { let commits: Commits }
        struct Payload: Decodable { let node: Pull }
        struct Response: Decodable { let data: Payload }
        let query = """
        query Checks($id: ID!) {
          node(id: $id) { ... on PullRequest {
            commits(last: 1) { nodes { commit { statusCheckRollup { contexts(first: 100) {
              nodes {
                ... on CheckRun { name status conclusion detailsUrl }
                ... on StatusContext { context state targetUrl }
              }
            } } } } }
          } }
        }
        """
        let data = try await read(["graphql", "-f", "query=" + query, "-f", "id=" + item.pr.id], as: item.account)
        return try JSONDecoder().decode(Response.self, from: data).data.node.commits.nodes.last?.commit.statusCheckRollup?.contexts.nodes ?? []
    }
}
