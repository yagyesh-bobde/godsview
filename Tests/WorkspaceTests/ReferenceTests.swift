import Foundation
import Testing
@testable import GitHubCore
@testable import GodsView

@Test func referenceScanFindsWholeWordsAndSplitsDefinitions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("godsview-refs-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let files = [
        "src/grid.ts": "export function useGridSize(section) {\n  return 1;\n}\n",
        "src/card.tsx": "import { useGridSize } from './grid';\nconst size = useGridSize(s); // useGridSizes is different\n",
        "src/other.ts": "const useGridSizeX = 1;\nconst a_useGridSize = 2;\n",
        "node_modules/lib/index.js": "useGridSize()\n",
        "assets/logo.png": "useGridSize",
    ]
    for (path, text) in files {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    // A link out of the checkout is never followed.
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("src/outside.ts"),
                                               withDestinationURL: root.appendingPathComponent("src/grid.ts"))

    let results = ReferenceScanner.scan(root: root, name: "useGridSize")
    #expect(results.definitions.map { "\($0.path):\($0.line)" } == ["src/grid.ts:1"])
    #expect(results.references.map { "\($0.path):\($0.line)" } == ["src/card.tsx:1", "src/card.tsx:2"])
    #expect(results.references.last?.text == "const size = useGridSize(s); // useGridSizes is different")
    #expect(!results.truncated)
    #expect(ReferenceScanner.scan(root: root, name: "not a name").count == 0)
}

@Test func namesArePickedFromTheCodeUnderAClick() {
    let line = PatchLine.parse("+  return useMemo(() => config.rows);")[0]
    let layout = DiffLineLayout(line.attributed(path: "a.ts", digits: 4), gutterLength: CodeTheme.gutterColumns(4))
    #expect(layout.identifier(around: 10) == "useMemo")   // inside the word
    #expect(layout.identifier(around: 16) == "useMemo")   // just after it
    #expect(layout.identifier(around: 31) == "rows")
    #expect(layout.identifier(around: 18) == nil)         // on "(()"
    #expect(ReferenceScanner.isIdentifier("$state") && !ReferenceScanner.isIdentifier("9lives"))
}

private struct OfflineCLI: CommandRunning {
    func run(_ arguments: [String], token: String?, input: Data?) async throws -> Data { throw CLIError("offline") }
}

@MainActor @Test func referencesShareTheRightColumnWithT3() throws {
    let data = """
    {"id":"p1","number":1,"title":"t","url":"https://github.com/acme/app/pull/1","repository":{"nameWithOwner":"acme/app"},
    "updatedAt":0,"isDraft":false,"headRefName":"b","baseRefName":"main","headRefOid":"abc123","bodyText":"",
    "additions":0,"deletions":0,"changedFiles":0,"labels":{"nodes":[]}}
    """
    let item = InboxItem(account: "sam", pr: try JSONDecoder().decode(PullRequest.self, from: Data(data.utf8)), queues: [])
    let review = ReviewSession()
    review.openT3()
    review.findReferences("useGridSize", item: item, client: GitHubClient(cli: OfflineCLI()))
    #expect(review.referencesOpen && !review.t3PanelOpen && review.rightPanelOpen)
    #expect(review.references?.name == "useGridSize" && review.references?.commit == "abc123")
    review.findReferences("not a name", item: item, client: GitHubClient(cli: OfflineCLI()))
    #expect(review.references?.name == "useGridSize")
    review.toggleT3()
    #expect(review.t3PanelOpen && !review.referencesOpen)
    review.closeRightPanel()
    #expect(!review.rightPanelOpen)
}
