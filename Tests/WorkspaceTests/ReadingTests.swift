import Foundation
import Testing
@testable import GodsView

@Test func markdownRetainsReviewHeadingsListsInlineLinksAndCode() {
    let blocks = MarkdownBlock.parse("""
    ## Validation

    1. Read the **review** on [GitHub](https://github.com/).
    2. Run the checks.

    ```swift
    let result = true
    ```
    """, relativeTo: nil)
    #expect(blocks.count == 4)
    #expect(blocks.first?.heading == 2)
    #expect(blocks[1].marker == "1.")
    #expect(blocks[2].marker == "2.")
    #expect(blocks.last?.code == true)
    #expect(blocks[1].text.runs.contains { $0.link?.host == "github.com" })
}

@Test func linkedIssueReferencesIncludeBranchNamesAndDeduplicate() {
    let text = "Fix APP-12 on feat/app-12-cache. See https://linear.app/example/issue/OPS-3/checks"
    #expect(LinearIssue.references(in: text) == ["APP-12", "OPS-3"])
}

private final class LinearProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let request = self.request
            var status = 200
            var headers = ["Content-Type": "application/json"]
            var payload = Data()
            if request.httpMethod == "DELETE" { status = 204 }
            else {
                var input = request.httpBody ?? Data()
                if input.isEmpty, let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 2048)
                    while true {
                        let n = stream.read(&buffer, maxLength: buffer.count)
                        if n <= 0 { break }
                        input.append(contentsOf: buffer.prefix(n))
                    }
                }
                let body = try JSONSerialization.jsonObject(with: input) as? [String: Any]
                let method = body?["method"] as? String
                var result: [String: Any] = [:]
                if method != "initialize" && request.value(forHTTPHeaderField: "Mcp-Session-Id") != "fixture" {
                    throw URLError(.userAuthenticationRequired)
                }
                switch method {
                case "initialize":
                    headers["Mcp-Session-Id"] = "fixture"
                    result = ["protocolVersion": "2025-03-26"]
                case "notifications/initialized": status = 202
                case "tools/list":
                    result = ["tools": [["name": "linear_1mcp_get_issue", "inputSchema": ["properties": ["fields": [:]]]]]]
                case "tools/call":
                    let params = body?["params"] as? [String: Any]
                    let args = params?["arguments"] as? [String: Any]
                    guard params?["name"] as? String == "linear_1mcp_get_issue", args?["id"] as? String == "APP-2",
                          (args?["fields"] as? [String])?.contains("title") == true else { throw URLError(.badURL) }
                    result = ["content": [["type": "text", "text": #"{"title":"Example","url":"https://linear.app/example/issue/APP-2","status":"Done"}"#]]]
                default: throw URLError(.unsupportedURL)
                }
                if let id = body?["id"] {
                    payload = try JSONSerialization.data(withJSONObject: ["jsonrpc":"2.0", "id":id, "result":result])
                    if method == "tools/call" {
                        headers["Content-Type"] = "text/event-stream"
                        payload = Data("event: message\r\ndata: ".utf8) + payload + Data("\r\n\r\n".utf8)
                    }
                }
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: payload)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@Test func linearUsesNegotiatedSessionAndDecodesStreamableIssue() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [LinearProtocol.self]
    let mcp = try LinearMCP(endpoint: "http://127.0.0.1:3050/mcp", transport: URLSession(configuration: config))
    try await mcp.connect()
    let issue = try await mcp.issue("APP-2")
    #expect(issue.status == "Done" && issue.title == "Example")
    await mcp.close()
}

@Test func markdownTablesKeepCellsAndLineBreaks() throws {
    let blocks = MarkdownBlock.parse(MarkdownHTML.inline("""
    | Adjacent tap | Before | Pilot |
    | --- | ---: | :---: |
    | **For you → New** | 477 ms<br>████ | 68 ms<br/>█ |
    | New → For you | 482 ms | 58 ms |
    """), relativeTo: nil)
    let table = try #require(blocks.first?.table)
    #expect(blocks.count == 1)
    #expect(table.headerRows == 1 && table.rows.count == 3)
    #expect(table.alignments == [.leading, .trailing, .center])
    #expect(String(table.rows[0][0].characters) == "Adjacent tap")
    #expect(String(table.rows[1][0].characters) == "For you → New")
    #expect(String(table.rows[1][1].characters) == "477 ms\n████")
    #expect(String(table.rows[2][2].characters) == "58 ms")
}

@Test func detailsBecomeCollapsibleSectionsAndCodeStaysAsWritten() {
    let source = """
    Intro with Array<String> and <b>bold</b>.

    <details>
    <summary>Method and verification status</summary>

    Same POCO, Android 15.<br>Five runs.

    <details open><summary>Inner</summary>Nested</details>
    </details>

    ```html
    <br> stays <details>
    ```
    """
    let segments = MarkdownHTML.segments(source)
    #expect(segments.count == 3)
    guard case .markdown(let intro) = segments[0], case .details(let summary, let open, let body) = segments[1],
          case .markdown(let code) = segments[2] else { Issue.record("unexpected segments \(segments)"); return }
    #expect(intro.contains("Array<String>") && intro.contains("**bold**"))
    #expect(summary == "Method and verification status" && !open)
    #expect(body.count == 2)
    if case .markdown(let text) = body[0] { #expect(text.contains("Android 15.\u{2028}Five runs.")) }
    if case .details(let inner, let innerOpen, _) = body[1] { #expect(inner == "Inner" && innerOpen) }
    #expect(code.contains("<br> stays <details>"))
    #expect(MarkdownHTML.inline(#"<img src="https://x.test/a.png" alt="Feed">"#) == "[Image: Feed](https://x.test/a.png)")
}

@Test func assetsAreRecognizedAndSizedForPreview() throws {
    #expect(AssetKind.of("src/assets/icons/message-count-bubble@2x.png") == .image)
    #expect(AssetKind.of("fonts/Inter.woff2") == .font && AssetKind.of("src/a.tsx") == nil)
    #expect(DecodedAsset.change(from: 2000, to: 2500) == "+500 bytes (+25%)")
    #expect(DecodedAsset.change(from: 4000, to: 3000)?.hasPrefix("−") == true)
    #expect(DecodedAsset.change(from: 10, to: 10) == nil)
    let png = FixtureCLI.png(size: 48, hue: 0.4)
    let decoded = DecodedAsset(png, kind: .image)
    #expect(decoded.bytes == png.count && decoded.image != nil)
    // The fixture draws at 48 points; its pixel size depends on the screen scale, so check the shape.
    let pixels = try #require(decoded.pixels)
    #expect(pixels.width == pixels.height && pixels.width >= 48)
}
