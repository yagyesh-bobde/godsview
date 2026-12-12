import Foundation
import Testing
@testable import GitHubCore
@testable import GodsView

private func file(_ path: String) -> ChangedFile {
    ChangedFile(filename: path, previousFilename: nil, status: "modified", sha: "blob", additions: 2, deletions: 1,
                patch: "@@ -1 +1 @@\n-before\n+after")
}

@Test func pathRulesSortAReactNativeReleaseIntoKinds() {
    let expected: [(String, FileKind)] = [
        (".github/workflows/pr-checks.yml", .ci),
        (".husky/pre-commit", .ci),
        ("App.tsx", .logic),
        ("CLAUDE.md", .docs),
        ("README.md", .docs),
        ("android/app/build.gradle", .build),
        ("android/settings.gradle", .build),
        ("android/app/src/main/AndroidManifest.xml", .build),
        ("android/app/src/main/java/com/kavana/android/MainActivity.kt", .logic),
        ("android/app/src/main/java/com/kavana/android/chat/inlinereply/ChatFollowMotion.kt", .logic),
        ("android/app/src/main/res/drawable/ic_send.xml", .assets),
        ("src/features/payments/PaywallScreen.tsx", .sensitive),
        ("src/components/PayButton.tsx", .sensitive),
        ("src/auth/useLogin.ts", .sensitive),
        ("src/components/AuthorAvatar.tsx", .logic),
        ("src/components/Display.tsx", .logic),
        ("package.json", .dependencies),
        ("yarn.lock", .dependencies),
        ("ios/Podfile.lock", .dependencies),
        ("gradle/libs.versions.toml", .dependencies),
        ("ios/App.xcodeproj/project.pbxproj", .build),
        ("babel.config.js", .build),
        ("src/__tests__/chat.test.tsx", .tests),
        ("android/app/src/test/java/StartupTimingTest.kt", .tests),
        ("assets/images/logo.png", .assets),
        ("src/__generated__/schema.ts", .generated),
        ("scripts/release.sh", .ci),
        (".eslintrc.js", .ci),
        ("config/settings.json", .config),
        ("LICENSE", .docs),
        ("bin/tool", .other),
    ]
    for (path, kind) in expected {
        #expect(FileKind.classify(path) == kind, "\(path)")
    }
}

@Test func pathWordsSplitCamelCaseAndSeparators() {
    #expect(FileKind.words("src/PayButton.kt") == ["src", "pay", "button", "kt"])
    #expect(FileKind.words("a/use_login-v2.ts") == ["a", "use", "login", "v2", "ts"])
}

@Test func groupingReordersFilesAndAddsOneHeaderPerSection() {
    let snapshot = ReviewSnapshot(["README.md", "src/a.ts", "package.json", "src/pay/Checkout.ts", "src/b.ts"].map(file))
    let grouped = snapshot.grouped { FileKind.classify($0).group }
    #expect(grouped.files.map(\.filename) == ["src/pay/Checkout.ts", "src/a.ts", "src/b.ts", "package.json", "README.md"])
    #expect(grouped.groups?.map(\.title) == ["Payments & auth", "App logic", "App logic", "Libraries", "Docs"])
    #expect(grouped.indices["package.json"] == 3)
    #expect(grouped.lines[3].map(\.text) == snapshot.lines[snapshot.indices["package.json"]!].map(\.text))
    #expect(grouped.group(of: "src/b.ts")?.title == "App logic")
    #expect(snapshot.groups == nil)

    let headers = grouped.tree.compactMap(\.section)
    #expect(headers.map(\.group.title) == ["Payments & auth", "App logic", "Libraries", "Docs"])
    #expect(headers[1].paths == ["src/a.ts", "src/b.ts"])
    #expect(headers[1].additions == 4)
    // Section headers sit at depth 0 and fold their files like folders.
    let logic = FileSection.key(FileKind.logic.group.id)
    let visible = FileTreeRow.visible(grouped.tree, filter: "", collapsed: [logic])
    #expect(!visible.contains { $0.file?.filename == "src/a.ts" })
    #expect(visible.contains { $0.file?.filename == "package.json" })
    #expect(grouped.tree.allSatisfy { $0.section != nil ? $0.depth == 0 : $0.depth >= 1 })
}

@MainActor @Test func aiReplyIsReadFromProseAndRankedByRisk() throws {
    let text = """
    Here you go:
    ```json
    {"groups":[
      {"name":"Docs","risk":"low","why":"Readme tweaks","files":["README.md"]},
      {"name":"Payments","risk":"high","why":"Charges users","files":["src/pay.ts","README.md"]},
      {"name":"Chat","risk":"medium","files":["src/chat.ts"]}
    ]}
    ```
    """
    let reply = try #require(AIFileGroups.parse(text))
    let assigned = AIFileGroups.assignments(reply)
    #expect(assigned["README.md"]?.title == "Docs")
    #expect(assigned["src/pay.ts"]?.detail == "High risk. Charges users")
    let snapshot = ReviewSnapshot(["README.md", "src/chat.ts", "src/pay.ts", "other.txt"].map(file))
    let groups = AIFileGroups()
    let grouped = snapshot.grouped { assigned[$0] ?? AIFileGroups.leftover }
    #expect(grouped.files.map(\.filename) == ["src/pay.ts", "src/chat.ts", "README.md", "other.txt"])
    #expect(groups.group(for: "missing") == AIFileGroups.leftover)
    #expect(AIFileGroups.parse("no json here") == nil)
    #expect(AIFileGroups.parse(#"{"groups":[]}"#) == nil)
}

@Test func svgFilesPreviewAsDrawingsInsteadOfXML() throws {
    let svg = ##"<svg width="24" height="24" viewBox="0 0 24 24" fill="none" xmlns="http://www.w3.org/2000/svg"><path d="M12 5L5 12L12 19M5 12H19" stroke-width="2" stroke="#F1F1F1"/></svg>"##
    let file = ChangedFile(filename: "src/assets/icons/arrow.svg", previousFilename: nil, status: "added", sha: "s",
                           additions: 1, deletions: 0, patch: "@@ -0,0 +1 @@\n+" + svg)
    #expect(file.asset == .vector)
    #expect(ReviewSnapshot([file]).lines[0].isEmpty)
    let decoded = DecodedAsset(Data(svg.utf8), kind: .vector)
    #expect(decoded.pixels == CGSize(width: 24, height: 24))
    let image = try #require(decoded.image)
    #expect(image.width >= 512)
    #expect(DecodedAsset(Data("not svg".utf8), kind: .vector).image == nil)
}

@Test func layersPutLogicFirstAndUILast() {
    let expected: [(String, FileLayer)] = [
        ("android/app/src/main/java/com/kavana/android/chat/inlinereply/ChatFollowMotion.kt", .ui),
        ("android/app/src/main/java/com/kavana/android/chat/inlinereply/InlineReplyLayoutManager.kt", .logic),
        ("android/app/src/main/java/com/kavana/android/chat/replyreveal/ReplyRevealView.kt", .ui),
        ("android/app/src/main/java/com/kavana/android/startup/StartupTiming.kt", .logic),
        ("android/app/src/main/java/com/kavana/android/MainActivity.kt", .logic),
        ("App.tsx", .logic),
        ("src/hooks/useReferral.tsx", .logic),
        ("src/referral/ReferralScreen.tsx", .ui),
        ("src/referral/components/InviteCard.tsx", .ui),
        ("src/referral/referral.styles.ts", .ui),
        ("src/referral/api/referralApi.ts", .logic),
        ("src/referral/__tests__/referral.test.ts", .tests),
        ("src/referral/assets/gift.svg", .assets),
        ("android/app/build.gradle", .setup),
        ("package.json", .setup),
    ]
    for (path, layer) in expected {
        #expect(FileLayer.classify(path) == layer, "\(path)")
    }
}

@Test func mixedSectionsSplitIntoPartsInReviewOrder() {
    let paths = ["src/referral/ReferralScreen.tsx", "src/referral/assets/gift.svg", "src/referral/api/referralApi.ts",
                 "src/referral/__tests__/referral.test.ts", "src/referral/useReferral.ts", "docs/a.md"]
    let referral = FileGroup(id: "ai-0000", title: "Referral", detail: "", rank: 0, tint: 0xFF6B6B)
    let docs = FileGroup(id: "ai-0001", title: "Docs", detail: "", rank: 1, tint: 0x8A8A8A)
    let grouped = ReviewSnapshot(paths.map(file)).grouped { $0.hasPrefix("docs/") ? docs : referral }
    #expect(grouped.files.map(\.filename) == ["src/referral/api/referralApi.ts", "src/referral/useReferral.ts",
                                              "src/referral/__tests__/referral.test.ts", "src/referral/ReferralScreen.tsx",
                                              "src/referral/assets/gift.svg", "docs/a.md"])
    let headers = grouped.tree.compactMap(\.section)
    #expect(headers.map(\.title) == ["Referral", "Logic", "Tests", "UI", "Assets & docs", "Docs"])
    #expect(headers.map(\.layer) == [nil, .logic, .tests, .ui, .assets, nil])
    #expect(headers[1].paths == ["src/referral/api/referralApi.ts", "src/referral/useReferral.ts"])
    // A section with one kind of file has no parts.
    #expect(grouped.layers?.last == .some(nil))
    #expect(grouped.tag(at: 3)?.title == "Referral · UI")
    #expect(grouped.tag(at: 5)?.title == "Docs")
    #expect(grouped.sectionKeys(of: "src/referral/ReferralScreen.tsx") ==
            [FileSection.key("ai-0000"), FileSection.key("ai-0000", layer: .ui)])
    // Folding a part hides only its files.
    let visible = FileTreeRow.visible(grouped.tree, filter: "", collapsed: [FileSection.key("ai-0000", layer: .ui)])
    #expect(!visible.contains { $0.file?.filename == "src/referral/ReferralScreen.tsx" })
    #expect(visible.contains { $0.file?.filename == "src/referral/assets/gift.svg" })
}
