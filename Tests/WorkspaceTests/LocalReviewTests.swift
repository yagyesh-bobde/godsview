import Foundation
import Testing
@testable import GitHubCore
@testable import GodsView

/// A small project on a `feature` branch with one commit, one edit and one new file.
struct LocalFixture: @unchecked Sendable {
    let folder: URL
    let preferences: UserDefaults
    private let suite: String

    init(name: String = "orbit-mobile") throws {
        let id = UUID().uuidString
        suite = "godsview-tests-" + id
        preferences = UserDefaults(suiteName: suite)!
        folder = URL(fileURLWithPath: "/private/tmp/godsview-\(id)/\(name)")
        try FileManager.default.createDirectory(at: folder.appending(path: "src"), withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        for (key, value) in ["user.name": "Riley", "user.email": "riley@example.com", "commit.gpgsign": "false"] { try git("config", key, value) }
        try write("src/grid.ts", "export const rows = 2;\nexport const columns = 3;\n")
        try commit("Start")
        try git("checkout", "-qb", "feat/card-grid")
        try write("src/grid.ts", "export const rows = 4;\nexport const columns = 3;\n")
        try commit("Use four rows")
        try write("src/grid.ts", "export const rows = 4;\nexport const columns = 6;\n")
        try write("src/layout.ts", "export function clamp(value: number, max: number) {\n  return Math.min(value, max);\n}\n")
    }

    func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: folder.appending(path: path)) }
    func commit(_ message: String) throws { try git("add", "-A"); try git("commit", "-qm", message) }
    func git(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
    func remove() {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        preferences.removePersistentDomain(forName: suite)
        UserDefaults.standard.removeObject(forKey: "localViewed." + folder.path)
    }
}

@MainActor @Test func localProjectOpensRemembersItsBranchAndSurvivesRelaunch() async throws {
    let box = try LocalFixture()
    defer { box.remove() }
    let store = Workspace(client: GitHubClient(cli: FixtureCLI()), preferences: box.preferences)
    await store.openLocalProject(box.folder.appending(path: "src").path)
    let item = try #require(store.selected)
    #expect(store.reviewingLocal && store.review.isLocal)
    #expect(item.local?.baseTitle == "main")
    await store.review.loadFiles(item, client: store.client)
    await store.review.loadCommits(item, client: store.client)
    #expect(store.review.files.map(\.filename) == ["src/grid.ts", "src/layout.ts"])
    #expect(store.review.commits.map(\.messageHeadline) == ["Use four rows"])
    #expect(store.review.commentTarget(path: "src/grid.ts", range: nil, item: item) == nil)
    store.review.openT3()
    #expect(!store.review.t3PanelOpen)

    await store.local.compare(with: "refs/heads/feat/card-grid")
    let own = try #require(store.selected)
    #expect(own.id == item.id)
    await store.review.loadFiles(own, client: store.client)
    #expect(store.review.snapshot?.additions == 4)
    #expect(LocalProjects.base(for: box.folder.path, in: box.preferences) == "refs/heads/feat/card-grid")
    #expect(LocalProjects.all(in: box.preferences).first?.folder == box.folder.path)

    let relaunched = Workspace(client: GitHubClient(cli: FixtureCLI()), preferences: box.preferences)
    #expect(relaunched.reviewingLocal && relaunched.review.isLocal)
    // Syncing GitHub must not take the reader away from their project.
    await relaunched.refresh()
    #expect(relaunched.reviewingLocal)
    await relaunched.openLocalProject(box.folder.path)
    #expect(relaunched.local.item?.local?.base == "refs/heads/feat/card-grid")
    relaunched.selection = relaunched.items.first?.id
    #expect(!relaunched.reviewingLocal && !relaunched.review.isLocal)
}

@MainActor @Test func aLocalFileNeedsAnotherLookAfterItChanges() async throws {
    let box = try LocalFixture()
    defer { box.remove() }
    let store = Workspace(client: GitHubClient(cli: FixtureCLI()), preferences: box.preferences)
    await store.openLocalProject(box.folder.path)
    let item = try #require(store.selected)
    await store.review.loadFiles(item, client: store.client)
    store.review.setViewed(true, paths: ["src/grid.ts", "src/layout.ts"], item: item, client: store.client)
    let viewed = store.review.cache.viewed(on: item)
    #expect(viewed.files == ["src/grid.ts": true, "src/layout.ts": true])

    try box.write("src/grid.ts", "export const rows = 5;\n")
    await store.local.refresh()
    await store.review.loadFiles(try #require(store.selected), client: store.client)
    #expect(viewed.files == ["src/grid.ts": false, "src/layout.ts": true])
}

@MainActor @Test func aLocalProblemKeepsTheLastDiff() async throws {
    let box = try LocalFixture()
    let store = Workspace(client: GitHubClient(cli: FixtureCLI()), preferences: box.preferences)
    await store.openLocalProject(box.folder.path)
    box.remove()
    await store.local.refresh()
    #expect(store.local.problem != nil)
    #expect(store.reviewingLocal)
    await store.openLocalProject("/nope")
    #expect(store.local.openError?.contains("no longer exists") == true)
}

@MainActor @Test func referencesInALocalProjectReadTheSnapshot() async throws {
    let box = try LocalFixture()
    defer { box.remove() }
    let store = Workspace(client: GitHubClient(cli: FixtureCLI()), preferences: box.preferences)
    await store.openLocalProject(box.folder.path)
    store.review.findReferences("clamp", item: try #require(store.selected), client: store.client)
    let search = try #require(store.review.references)
    for _ in 0..<200 {
        if case .done = search.phase { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    guard case .done(let results) = search.phase else { Issue.record("The search did not finish"); return }
    #expect(results.definitions.map(\.path) == ["src/layout.ts"])
    #expect(search.url(for: results.definitions[0])?.path == box.folder.path + "/src/layout.ts")
}

@MainActor @Test func aLocalReviewCanShowAnotherBranchAndComeBack() async throws {
    let box = try LocalFixture()
    defer { box.remove() }
    let store = Workspace(client: GitHubClient(cli: FixtureCLI()), preferences: box.preferences)
    await store.openLocalProject(box.folder.path)
    let feature = "refs/heads/feat/card-grid"
    await store.local.compare(with: feature)
    // Showing the branch it was compared with falls back to the default branch.
    await store.local.show(branch: feature)
    #expect(store.local.item?.local?.base == "refs/heads/main")
    await store.review.loadFiles(try #require(store.selected), client: store.client)
    #expect(store.review.files.map(\.filename) == ["src/grid.ts"])
    await store.local.refresh()
    #expect(store.local.item?.local?.head == feature)

    let relaunched = Workspace(client: GitHubClient(cli: FixtureCLI()), preferences: box.preferences)
    #expect(relaunched.local.item?.local?.head == feature)
    await store.local.swap()
    #expect(store.local.item?.local?.head == "refs/heads/main" && store.local.item?.local?.base == feature)
    await store.local.show(branch: nil)
    #expect(store.local.item?.local?.head == nil && store.reviewingLocal)
}
