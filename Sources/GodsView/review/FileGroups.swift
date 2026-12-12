import Foundation

/// How the file tree, and the diff that follows it, orders a PR's changed files.
enum FileGrouping: String, CaseIterable, Sendable {
    /// Repository folders, as GitHub lists them.
    case folders = "Folders"
    /// Sections chosen from each path by fixed rules, the riskiest first.
    case kind = "Type"
    /// Feature sections that T3 picks after reading the PR.
    case ai = "AI"

    static let preferenceKey = "fileGrouping"
}

/// One section of a grouped file list. A lower `rank` is reviewed earlier.
struct FileGroup: Hashable, Sendable {
    let id: String
    let title: String
    /// Why this section matters, shown as a tooltip.
    let detail: String
    let rank: Int
    let tint: UInt32
}

/// A section's header row in the tree, with what the header needs to draw itself.
struct FileSection: Sendable {
    let group: FileGroup
    let paths: [String]
    let additions: Int
    let deletions: Int

    /// Tree rows use this path, so a header folds like a folder.
    var key: String { Self.key(group.id) }
    static func key(_ id: String) -> String { "\u{1}group/" + id }
}

/// The kinds of change a reviewer usually wants to tell apart, most important first.
enum FileKind: Int, CaseIterable, Sendable {
    case sensitive, logic, dependencies, build, ci, config, tests, docs, assets, generated, other

    var group: FileGroup {
        let (title, detail, tint): (String, String, UInt32) = switch self {
        case .sensitive: ("Payments & auth", "Code whose path mentions payments, billing, login or security", 0xFF6B6B)
        case .logic: ("App logic", "Source code that changes how the app behaves", 0x08C0EF)
        case .dependencies: ("Libraries", "Packages, versions and lock files", 0xFFA359)
        case .build: ("Build & Gradle", "Gradle, manifests, Xcode projects and bundler settings", 0xFFCA00)
        case .ci: ("CI & tooling", "Workflows, git hooks, scripts and lint settings", 0xBDA8F5)
        case .config: ("Config", "Settings and data files", 0x69B1FF)
        case .tests: ("Tests", "Tests, mocks and fixtures", 0x07C480)
        case .docs: ("Docs", "Markdown and other written docs", 0x5ECC71)
        case .assets: ("Assets & resources", "Images, fonts, sounds and Android resources", 0xFF678D)
        case .generated: ("Generated", "Files a tool wrote. Usually safe to skim", 0x8A8A8A)
        case .other: ("Other", "Files no rule matched", 0xADADB1)
        }
        return FileGroup(id: "kind-\(rawValue)", title: title, detail: detail, rank: rawValue, tint: tint)
    }

    /// Picks a kind from the path alone, so it is instant and always gives the same answer.
    static func classify(_ path: String) -> FileKind {
        let lower = path.lowercased()
        let parts = lower.split(separator: "/").map(String.init)
        let name = parts.last ?? lower
        let folders = Set(parts.dropLast())
        let ext = (name as NSString).pathExtension

        if folders.contains(where: { generatedFolders.contains($0) }) || generatedExtensions.contains(ext)
            || name.hasSuffix(".min.js") || name.hasSuffix(".min.css") || name.hasSuffix(".js.map") {
            return .generated
        }
        if parts.first.map(ciRoots.contains) == true || ciNames.contains(name)
            || toolingPrefixes.contains(where: name.hasPrefix) {
            return .ci
        }
        if dependencyNames.contains(name) || (ext == "patch" && folders.contains("patches"))
            || lower.hasPrefix(".yarn/") || lower.contains("gradle/libs.versions.toml") {
            return .dependencies
        }
        if buildNames.contains(name) || buildExtensions.contains(ext) || name.hasSuffix(".gradle.kts")
            || name.hasPrefix("dockerfile") || lower.contains("gradle/wrapper/") {
            return .build
        }
        if folders.contains(where: { testFolders.contains($0) }) || isTestName(name) { return .tests }
        if assetExtensions.contains(ext) || lower.contains(".xcassets/") || isAndroidResource(parts) { return .assets }
        if docExtensions.contains(ext) || parts.first == "docs"
            || ["license", "changelog", "notice", "authors"].contains(where: name.hasPrefix) {
            return .docs
        }
        if sourceExtensions.contains(ext) { return isSensitive(path) ? .sensitive : .logic }
        if ext == "sh" || ext == "bash" || ext == "zsh" || parts.first == "scripts" { return .ci }
        if configExtensions.contains(ext) || name.hasPrefix(".env") { return .config }
        return .other
    }

    /// Words that mark money, sign-in or security code. Short words must match a whole word of
    /// the path, so `author` is not `auth` and `display` is not `pay`.
    static func isSensitive(_ path: String) -> Bool {
        let lower = path.lowercased()
        if sensitiveFragments.contains(where: lower.contains) { return true }
        return !words(path).isDisjoint(with: sensitiveWords)
    }

    /// Splits `src/PayButton.kt` into `src`, `pay`, `button` and `kt`.
    static func words(_ path: String) -> Set<String> {
        var result = Set<String>(), word = ""
        var previous: Character?
        for character in path {
            let boundary = !(character.isLetter || character.isNumber)
                || (character.isUppercase && previous.map { $0.isLowercase || $0.isNumber } == true)
            if boundary, !word.isEmpty { result.insert(word.lowercased()); word = "" }
            if character.isLetter || character.isNumber { word.append(character) }
            previous = character
        }
        if !word.isEmpty { result.insert(word.lowercased()) }
        return result
    }

    private static func isTestName(_ name: String) -> Bool {
        let base = (name as NSString).deletingPathExtension
        return name.contains(".test.") || name.contains(".spec.") || base.hasSuffix("test") || base.hasSuffix("tests")
            || base.hasSuffix("_test") || base.hasPrefix("test_")
    }

    private static func isAndroidResource(_ parts: [String]) -> Bool {
        guard let res = parts.firstIndex(of: "res"), res + 1 < parts.count - 1 else { return false }
        let folder = parts[res + 1]
        return ["drawable", "mipmap", "raw", "font", "layout", "values", "anim", "color", "xml", "menu", "navigation"]
            .contains { folder.hasPrefix($0) }
    }

    private static let generatedFolders: Set<String> = ["__generated__", "generated", "dist", "build", "__snapshots__", "pods"]
    private static let generatedExtensions: Set<String> = ["snap", "lockb"]
    private static let ciRoots: Set<String> = [".github", ".husky", ".circleci", ".buildkite", "fastlane", ".gitlab", ".vscode", ".idea"]
    private static let ciNames: Set<String> = [
        ".gitlab-ci.yml", ".pre-commit-config.yaml", "codemagic.yaml", "bitrise.yml", "azure-pipelines.yml",
        "jenkinsfile", ".gitignore", ".gitattributes", ".editorconfig", ".nvmrc", ".node-version", ".watchmanconfig",
        ".npmrc", ".yarnrc", ".yarnrc.yml", "lefthook.yml", ".lintstagedrc", ".swiftlint.yml", "detekt.yml",
    ]
    private static let toolingPrefixes = [".eslint", "eslint.config", ".prettier", "prettier.config", ".stylelint", "commitlint", ".commitlint"]
    private static let dependencyNames: Set<String> = [
        "package.json", "yarn.lock", "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "pnpm-workspace.yaml",
        "bun.lock", "podfile", "podfile.lock", "gemfile", "gemfile.lock", "cargo.toml", "cargo.lock", "go.mod", "go.sum",
        "requirements.txt", "pipfile", "pipfile.lock", "poetry.lock", "pyproject.toml", "uv.lock", "package.swift",
        "package.resolved", "libs.versions.toml", "composer.json", "composer.lock", "pubspec.yaml", "pubspec.lock",
        "cartfile", "cartfile.resolved", "mix.exs", "mix.lock",
    ]
    private static let buildNames: Set<String> = [
        "gradle.properties", "gradlew", "gradlew.bat", "makefile", "cmakelists.txt", "androidmanifest.xml", "info.plist",
        "babel.config.js", "metro.config.js", "webpack.config.js", "vite.config.ts", "vite.config.js", "rollup.config.js",
        "tsconfig.json", "app.json", "app.config.js", "app.config.ts", "eas.json", "react-native.config.js",
        "jest.config.js", "jest.config.ts", "next.config.js", "next.config.mjs", "tailwind.config.js", "tailwind.config.ts",
        "proguard-rules.pro", "build.xcconfig", "podfile.properties.json", "google-services.json", "googleservice-info.plist",
    ]
    private static let buildExtensions: Set<String> = ["gradle", "pro", "pbxproj", "xcconfig", "xcscheme", "xcworkspacedata", "entitlements", "cmake", "mk", "podspec"]
    private static let testFolders: Set<String> = ["test", "tests", "__tests__", "__mocks__", "spec", "specs", "androidtest", "e2e", "fixtures", "testutils", "uitests"]
    private static let assetExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "avif", "ico", "svg", "heic", "pdf", "ttf", "otf", "woff", "woff2",
        "mp3", "wav", "m4a", "aac", "ogg", "caf", "mp4", "mov", "webm", "lottie", "riv",
    ]
    private static let docExtensions: Set<String> = ["md", "mdx", "markdown", "txt", "rst", "adoc"]
    private static let sourceExtensions: Set<String> = [
        "kt", "kts", "java", "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "ts", "tsx", "js", "jsx", "mjs", "cjs",
        "py", "go", "rb", "rs", "dart", "cs", "php", "scala", "vue", "svelte", "sql", "graphql", "gql", "ex", "exs",
    ]
    private static let configExtensions: Set<String> = ["json", "jsonc", "json5", "yml", "yaml", "toml", "xml", "plist", "properties", "ini", "cfg", "conf", "env"]
    private static let sensitiveFragments = [
        "payment", "billing", "checkout", "purchase", "subscription", "paywall", "inapp", "razorpay", "stripe",
        "revenuecat", "invoice", "refund", "oauth", "signin", "signup", "password", "credential", "keychain",
        "encrypt", "decrypt", "biometric",
    ]
    private static let sensitiveWords: Set<String> = [
        "pay", "payments", "iap", "wallet", "auth", "login", "logout", "otp", "jwt", "crypto", "security", "secure",
        "permission", "permissions",
    ]
}
