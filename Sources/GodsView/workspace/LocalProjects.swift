import AppKit
import GitHubCore

/// Projects on this Mac that ⌘K can compare: folders opened before, then the ones chosen for T3.
struct LocalProject: Identifiable, Equatable {
    let folder: String
    var id: String { folder }
    var name: String { (folder as NSString).lastPathComponent }
    var path: String { (folder as NSString).abbreviatingWithTildeInPath }
}

enum LocalProjects {
    private static let recentKey = "localProjects"
    private static func baseKey(_ folder: String) -> String { "localDiffBase." + folder }

    static func all(in defaults: UserDefaults = .standard) -> [LocalProject] {
        let chosen = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix(T3Projects.key("")) }
            .compactMap { $0.value as? String }.filter { !$0.isEmpty }
            .sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
        var seen = Set<String>()
        return ((defaults.stringArray(forKey: recentKey) ?? []) + chosen)
            .filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0) }
            .map(LocalProject.init)
    }

    /// Moves the folder to the front, so the projects used most recently come first.
    static func opened(_ folder: String, in defaults: UserDefaults = .standard) {
        let others = (defaults.stringArray(forKey: recentKey) ?? []).filter { $0 != folder }
        defaults.set(Array(([folder] + others).prefix(40)), forKey: recentKey)
    }

    /// The branch each project is compared with. Nil until one is chosen.
    static func base(for folder: String, in defaults: UserDefaults = .standard) -> String? { defaults.string(forKey: baseKey(folder)) }
    static func setBase(_ ref: String, for folder: String, in defaults: UserDefaults = .standard) { defaults.set(ref, forKey: baseKey(folder)) }

    @MainActor static func chooseFolder() -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Compare"
        panel.message = "Choose a project folder to see its changes."
        return panel.runModal() == .OK ? panel.url?.path : nil
    }
}

/// The local project under review. It keeps the same identity while its files and its compare
/// branch change, so refreshing never loses the reader's place.
@MainActor @Observable
final class LocalReview {
    private(set) var item: InboxItem?
    private(set) var branches: [LocalBranch] = []
    private(set) var refreshing = false
    /// Why the last refresh failed. The last good diff stays on screen.
    private(set) var problem: String?
    /// Why a project could not be opened at all, shown as an alert.
    var openError: String?
    @ObservationIgnored private let preferences: UserDefaults?
    @ObservationIgnored private var request = UUID()
    private static let key = "localReview"

    init(preferences: UserDefaults?) {
        self.preferences = preferences
        item = preferences?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(InboxItem.self, from: $0) }
    }

    /// Returns true when the project is ready to show.
    func open(_ path: String) async -> Bool {
        let id = UUID()
        request = id
        refreshing = true
        defer { if request == id { refreshing = false } }
        do {
            let repository = try await LocalRepository.containing(path)
            let next = try await repository.snapshot(comparedWith: preferences.flatMap { LocalProjects.base(for: repository.folder, in: $0) })
            guard request == id else { return false }
            if item?.id != next.id { branches = [] }
            show(next)
            if let preferences { LocalProjects.opened(repository.folder, in: preferences) }
            return true
        } catch {
            if request == id { openError = error.localizedDescription }
            return false
        }
    }

    func refresh() async {
        guard let local = item?.local else { return }
        await load(LocalRepository(folder: local.folder), head: local.head, base: local.base)
    }

    func compare(with ref: String) async {
        guard let local = item?.local else { return }
        if let preferences { LocalProjects.setBase(ref, for: local.folder, in: preferences) }
        await load(LocalRepository(folder: local.folder), head: local.head, base: ref)
    }

    /// Reads another branch, or the files as they are now when `ref` is nil. A branch compared
    /// with itself is always empty, so that choice starts from the project's default branch.
    func show(branch ref: String?) async {
        guard let local = item?.local else { return }
        await load(LocalRepository(folder: local.folder), head: ref, base: ref == local.base ? nil : local.base)
    }

    /// Turns the comparison around, for when the other branch is the one with new work.
    func swap() async {
        guard let local = item?.local, let head = local.head else { return }
        await load(LocalRepository(folder: local.folder), head: local.base, base: head)
    }

    func loadBranches() async {
        guard let folder = item?.local?.folder else { return }
        do {
            let loaded = try await LocalRepository(folder: folder).branches()
            if item?.local?.folder == folder { branches = loaded }
        } catch { problem = error.localizedDescription }
    }

    private func load(_ repository: LocalRepository, head: String?, base: String?) async {
        let id = UUID()
        request = id
        refreshing = true
        defer { if request == id { refreshing = false } }
        do {
            let next = if let head { try await repository.review(of: head, comparedWith: base) }
                else { try await repository.snapshot(comparedWith: base) }
            if request == id { show(next) }
        } catch {
            if request == id { problem = error.localizedDescription }
        }
    }

    private func show(_ next: InboxItem) {
        problem = nil
        // An unchanged project keeps its item, so nothing on screen reloads.
        guard item?.id != next.id || item?.pr.diffRevision != next.pr.diffRevision || item?.local != next.local else { return }
        item = next
        preferences?.set(try? JSONEncoder().encode(next), forKey: Self.key)
    }
}
