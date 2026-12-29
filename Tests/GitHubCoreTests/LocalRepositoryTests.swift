import Foundation
import Testing
@testable import GitHubCore

/// A throwaway repository with a `main` branch and a `feature` branch.
private struct Sandbox {
    let root: URL
    var folder: URL { root.appending(path: "work tree") }
    var repository: LocalRepository { LocalRepository(folder: folder.path, store: root.appending(path: "store")) }

    init() throws {
        root = URL(fileURLWithPath: "/private/tmp").appending(path: "godsview-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try git("init", "-q", "-b", "main")
        try git("config", "user.name", "Riley")
        try git("config", "user.email", "riley@example.com")
        try git("config", "commit.gpgsign", "false")
        try write("a.txt", "one\ntwo\nthree\n")
        try write("old name.txt", (1...20).map { "line \($0)\n" }.joined())
        try write("gone.txt", "bye\n")
        try write(".gitignore", "ignored.txt\n")
        try git("add", "-A")
        try git("commit", "-qm", "Start")
    }

    @discardableResult func git(_ arguments: String...) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "git \(arguments)")
        return String(decoding: data, as: UTF8.self)
    }

    func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: folder.appending(path: path)) }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func localDiffShowsCommittedUncommittedAndNewFilesWithoutTouchingTheRepository() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    try box.git("checkout", "-qb", "feature")
    try box.write("a.txt", "one\n2\nthree\n")
    try box.git("commit", "-qam", "Change two")
    try box.git("mv", "old name.txt", "néw name.txt")
    try FileManager.default.removeItem(at: box.folder.appending(path: "gone.txt"))
    try box.write("new.txt", "diff --git a/x b/x\nno line break at the end")
    try box.write("ignored.txt", "secret")
    try Data([0, 1, 2, 0]).write(to: box.folder.appending(path: "image.png"))
    let status = try box.git("status", "--porcelain"), objects = try box.git("count-objects")

    let item = try await box.repository.snapshot(comparedWith: "refs/heads/main")
    let files = try await box.repository.files(on: item, commit: nil)
    let byName = Dictionary(uniqueKeysWithValues: files.map { ($0.filename, $0) })
    #expect(Set(byName.keys) == ["a.txt", "néw name.txt", "gone.txt", "new.txt", "image.png"])
    #expect(byName["a.txt"]?.patch == "@@ -1,3 +1,3 @@\n one\n-two\n+2\n three")
    #expect(byName["a.txt"]?.additions == 1)
    #expect(byName["néw name.txt"]?.status == "renamed")
    #expect(byName["néw name.txt"]?.previousFilename == "old name.txt")
    #expect(byName["gone.txt"]?.status == "removed")
    #expect(byName["new.txt"]?.patch == "@@ -0,0 +1,2 @@\n+diff --git a/x b/x\n+no line break at the end\n\\ No newline at end of file")
    #expect(byName["image.png"]?.patch == nil)
    #expect(try await box.repository.blob(#require(byName["image.png"]).sha) == Data([0, 1, 2, 0]))
    #expect(try await box.repository.contents(of: "old name.txt", at: #require(item.pr.baseRefOid)).count > 100)

    #expect(try box.git("status", "--porcelain") == status)
    #expect(try box.git("count-objects") == objects)
    #expect(item.local?.branch == "feature")
    #expect(item.pr.baseRefName == "main")
}

@Test func localDiffStartsWhereTheBranchLeftItsBase() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    try box.git("checkout", "-qb", "feature")
    try box.write("mine.txt", "mine\n")
    try box.git("add", "-A")
    try box.git("commit", "-qm", "Mine: one | two")
    try box.git("checkout", "-q", "main")
    try box.write("theirs.txt", "theirs\n")
    try box.git("add", "-A")
    try box.git("commit", "-qm", "Theirs")
    try box.git("checkout", "-q", "feature")

    let item = try await box.repository.snapshot(comparedWith: "refs/heads/main")
    #expect(try await box.repository.files(on: item, commit: nil).map(\.filename) == ["mine.txt"])
    let commits = try await box.repository.commits(on: item)
    #expect(commits.map(\.messageHeadline) == ["Mine: one | two"])
    #expect(try await box.repository.files(on: item, commit: commits[0].oid).map(\.filename) == ["mine.txt"])
    // The first commit has no parent.
    let first = try box.git("rev-parse", "main~1").trimmingCharacters(in: .newlines)
    #expect(try await box.repository.files(on: item, commit: first).count == 4)
    // Comparing a branch with itself leaves only uncommitted work.
    let own = try await box.repository.snapshot(comparedWith: "refs/heads/feature")
    #expect(try await box.repository.files(on: own, commit: nil).isEmpty)
    #expect(try await box.repository.commits(on: own).isEmpty)
}

@Test func localSnapshotChangesOnlyWithTheWork() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    let first = try await box.repository.snapshot(comparedWith: nil)
    #expect(first.local?.base == "refs/heads/main")
    #expect(try await box.repository.snapshot(comparedWith: nil).pr.diffRevision == first.pr.diffRevision)
    try box.write("a.txt", "changed\n")
    let second = try await box.repository.snapshot(comparedWith: "refs/heads/deleted-branch")
    #expect(second.pr.diffRevision != first.pr.diffRevision)
    #expect(second.id == first.id)
    #expect(second.local?.base == "refs/heads/main")
    // The older snapshot still reads its own files.
    #expect(try await box.repository.contents(of: "a.txt", at: #require(first.pr.headRefOid)) == Data("one\ntwo\nthree\n".utf8))
}

@Test func localBranchesAndErrorsAreClear() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    try box.git("branch", "other")
    try box.git("update-ref", "refs/remotes/origin/main", "HEAD")
    try box.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main")
    let branches = try await box.repository.branches()
    #expect(Set(branches.map(\.title)) == ["main", "other", "origin/main"])
    #expect(branches.filter(\.current).map(\.title) == ["main"])
    #expect(try await box.repository.snapshot(comparedWith: nil).local?.base == "refs/remotes/origin/main")
    try FileManager.default.createDirectory(at: box.folder.appending(path: "sub"), withIntermediateDirectories: true)
    let found = try await LocalRepository.containing(box.folder.appending(path: "sub").path)
    #expect(found.folder == box.folder.path)
    await #expect(throws: CLIError.self) { try await LocalRepository.containing(box.root.path) }
    await #expect(throws: CLIError.self) { try await LocalRepository.containing("/nope") }
}

@Test func localDiffHandlesAFileThatBecomesALink() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    try FileManager.default.removeItem(at: box.folder.appending(path: "a.txt"))
    try FileManager.default.createSymbolicLink(atPath: box.folder.appending(path: "a.txt").path, withDestinationPath: "gone.txt")
    try box.write("gone.txt", "hello\n")
    let item = try await box.repository.snapshot(comparedWith: nil)
    let files = try await box.repository.files(on: item, commit: nil)
    #expect(files.map(\.filename) == ["a.txt", "gone.txt"])
    #expect(files[0].patch?.contains("+gone.txt") == true)
    #expect(files[1].patch == "@@ -1 +1 @@\n-bye\n+hello")
}

@Test func twoBranchesCompareWithoutTheWorkingCopy() async throws {
    let box = try Sandbox()
    defer { box.remove() }
    try box.git("checkout", "-qb", "release")
    try box.write("a.txt", "one\n2\nthree\n")
    try box.git("commit", "-qam", "Change two")
    try box.git("checkout", "-q", "main")
    try box.write("draft.txt", "not part of either branch\n")

    let item = try await box.repository.review(of: "refs/heads/release", comparedWith: "refs/heads/main")
    #expect(item.local?.branch == "release" && item.local?.head == "refs/heads/release")
    #expect(try await box.repository.files(on: item, commit: nil).map(\.filename) == ["a.txt"])
    // The branch's own last commit counts; there is no recorded working copy to leave out.
    #expect(try await box.repository.commits(on: item).map(\.messageHeadline) == ["Change two"])
    let reverse = try await box.repository.review(of: "refs/heads/main", comparedWith: "refs/heads/release")
    #expect(try await box.repository.files(on: reverse, commit: nil).isEmpty)
    #expect(try box.git("branch", "--show-current") == "main\n")
    await #expect(throws: CLIError.self) { try await box.repository.review(of: "refs/heads/nope", comparedWith: nil) }
}
