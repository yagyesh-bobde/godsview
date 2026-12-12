import AppKit

/// A lightweight lexical pass using the Pierre Dark colors from T3 Code.
enum CodeColors {
    private static let codeExtensions: Set<String> = [
        "swift", "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts", "java", "kt", "go", "rs", "c", "h", "cpp", "cs", "json",
    ]
    private static let scriptExtensions: Set<String> = ["js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts"]
    private static let hashExtensions: Set<String> = ["py", "rb", "sh", "bash", "zsh", "yaml", "yml", "toml"]
    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdx"]

    private static let comment = CodeTheme.color(0x737373)
    private static let literal = CodeTheme.color(0x5ECC71)
    private static let keyword = CodeTheme.color(0xFF678D)
    private static let typeName = CodeTheme.color(0xD568EA)
    private static let number = CodeTheme.color(0x68CDF2)
    private static let constant = CodeTheme.color(0xFFD452)
    private static let identifier = CodeTheme.color(0xFFA359)
    private static let function = CodeTheme.color(0x9D6AFB)
    private static let punctuation = CodeTheme.color(0x636363)
    private static let operation = CodeTheme.color(0x08C0EF)
    private static let heading = CodeTheme.color(0xFF855E)

    private struct Rules {
        let expression: NSRegularExpression
        let colors: [NSColor]

        init(_ tokens: [(String, NSColor)]) {
            expression = try! NSRegularExpression(pattern: tokens.map { "(" + $0.0 + ")" }.joined(separator: "|"),
                                                  options: .anchorsMatchLines)
            colors = tokens.map(\.1)
        }

        func apply(to content: NSMutableAttributedString, in searchRange: NSRange) {
            expression.enumerateMatches(in: content.string, options: [.withTransparentBounds, .withoutAnchoringBounds], range: searchRange) { match, _, _ in
                guard let match, let index = colors.indices.first(where: { match.range(at: $0 + 1).location != NSNotFound }) else { return }
                content.addAttribute(.foregroundColor, value: colors[index], range: match.range)
            }
        }
    }

    private static let stringPattern = ##""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'"##
    private static let numberPattern = #"\b(?:0x[0-9a-fA-F]+|\d+(?:\.\d+)?)\b"#
    private static let uppercaseName = #"\b[A-Z][A-Za-z0-9_]*\b"#
    private static let codeComment = #"//[^\n]*|/\*[\s\S]*?(?:\*/|\z)"#
    private static let codeKeywords = #"\b(?:actor|as|async|await|break|case|catch|class|const|continue|default|defer|else|enum|export|extends|final|fn|for|from|func|function|guard|if|impl|import|in|interface|let|match|new|override|private|public|return|self|static|struct|switch|throw|throws|trait|try|type|var|while)\b"#
    private static let code = Rules([
        (codeComment, comment), (stringPattern, literal), (codeKeywords, keyword),
        (#"\b(?:false|true)\b"#, number), (#"\b(?:nil|null)\b"#, constant),
        (uppercaseName, typeName), (numberPattern, number),
    ])
    private static let script = Rules([
        (codeComment, comment), (stringPattern + #"|`(?:\\.|[^`\\\n])*`"#, literal),
        (#"\btype(?=\s*\{)"#, identifier),
        (#"\b(?:number|string|boolean|unknown|any|never|void|bigint|symbol|object|undefined)\b"#, typeName),
        (codeKeywords, keyword), (#"\b(?:true|false)\b"#, number), (#"\bnull\b|(?<!\.)\b[A-Z][A-Z0-9_]{1,}\b"#, constant),
        (numberPattern, number), (#"(?<=\.)[A-Z][\w$]*"#, identifier), (uppercaseName, typeName),
        (#"[a-z_$][\w$]*(?=\s*(?:\(|=>))"#, function),
        (#"[a-z_$][\w$]*"#, identifier),
        (#"\?\.?|:(?=\s*(?:number|string|boolean)\b)"#, keyword),
        (#"[=<>!&|+*/%~-]"#, operation), (#"[\[\]{}(),;.:]"#, punctuation),
    ])
    private static let hash = Rules([
        (##"(?<![\w$])#[^\n]*"##, comment), (stringPattern, literal),
        (#"\b(?:and|as|class|def|elif|else|end|for|from|if|import|in|is|lambda|module|not|or|pass|require|return|self|then|while|yield)\b"#, keyword),
        (#"\b(?:true|false|True|False|yes|no)\b"#, number), (#"\b(?:nil|none|None|null)\b"#, constant),
        (uppercaseName, typeName), (numberPattern, number),
    ])
    private static let yaml = Rules([(#"[A-Za-z_][\w.-]*(?=[ \t]*:(?:\s|$))"#, identifier)])
    private static let markdown = Rules([
        (##"(?<!\S)#{1,6}(?=\s)"##, function),
        (##"(?<=#)\s+[^\n]+"##, heading),
        (#"`+[^`\n]+`+"#, literal), (#"\*\*[^*\n]+\*\*"#, constant),
        (#"\||(?<!\S)[+*-](?=\s)"#, punctuation),
    ])

    static func apply(to content: NSMutableAttributedString, path: String, startOffset: Int = 0) {
        guard content.length < 512_000, startOffset <= content.length else { return }
        let range = NSRange(location: startOffset, length: content.length - startOffset)
        let ext = (path as NSString).pathExtension.lowercased()
        if markdownExtensions.contains(ext) {
            markdown.apply(to: content, in: range)
        } else if scriptExtensions.contains(ext) {
            script.apply(to: content, in: range)
        } else if codeExtensions.contains(ext) {
            code.apply(to: content, in: range)
        } else if hashExtensions.contains(ext) {
            if ext == "yaml" || ext == "yml" { yaml.apply(to: content, in: range) }
            hash.apply(to: content, in: range)
        }
    }
}
