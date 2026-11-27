import SwiftUI
import GitHubCore

struct IntegrationSettings: View {
    let store: Workspace
    let shortcut: LauncherShortcut
    @AppStorage("linearMCPEnabled") private var enabled = false
    @AppStorage("linearMCPEndpoint") private var endpoint = LinearMCP.defaultEndpoint
    @State private var status: String?
    @State private var testing = false
    @State private var probes = 0

    var body: some View {
        Form {
            Section("Layout") {
                Toggle("Pull requests sidebar", isOn: Binding(get: { store.pullRequestSidebarEnabled },
                                                              set: { store.pullRequestSidebarEnabled = $0 }))
                Text("Show the list of pull requests on the right edge (⇧⌘B toggles it). When it is off, switch pull requests with ⌘K.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ShortcutSettings(shortcut: shortcut)
            if !store.hiddenRepositories.isEmpty {
                Section("Hidden repositories") {
                    ForEach(store.hiddenRepositories.sorted(), id: \.self) { name in
                        HStack {
                            Text(name).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Show") { store.showRepository(name) }.accessibilityLabel("Show " + name)
                        }
                    }
                }
            }
            Section("Linear") {
                Toggle("Linear MCP", isOn: $enabled)
                Text("Show issues referenced in a pull request’s title, branch, or description in Summary.")
                    .font(.callout).foregroundStyle(.secondary)
                if enabled {
                    TextField("MCP endpoint", text: $endpoint).textFieldStyle(.roundedBorder)
                }
                HStack {
                    Button("Check connection") { probes += 1 }.disabled(testing)
                    if testing { ProgressView().controlSize(.small) }
                    if let status { Text(status).font(.caption).textSelection(.enabled) }
                }
            }
            T3Settings(store: store)
        }.formStyle(.grouped).frame(width: 520, height: 600)
            .task(id: [endpoint, String(probes), String(enabled)]) {
                status = nil
                testing = true
                defer { if !Task.isCancelled { testing = false } }
                do {
                    try await Task.sleep(for: .milliseconds(350))
                    let session = try LinearMCP(endpoint: endpoint)
                    do { try await session.connect() }
                    catch { await session.close(); throw error }
                    await session.close()
                    if !Task.isCancelled { status = "Linear MCP detected" }
                } catch { if !Task.isCancelled { status = error.localizedDescription } }
            }
    }
}

struct LinkedIssuesView: View {
    let pr: PullRequest
    @AppStorage("linearMCPEnabled") private var enabled = false
    @AppStorage("linearMCPEndpoint") private var endpoint = LinearMCP.defaultEndpoint
    @State private var issues: [LinearIssue] = []
    @State private var problem: String?
    @State private var loading = true
    @State private var retry = 0

    var body: some View {
        if enabled {
            let ids = LinearIssue.references(in: [pr.title, pr.headRefName, pr.body ?? pr.bodyText].joined(separator: "\n"))
            if !ids.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    Label("Linear issues", systemImage: "link").font(.headline)
                    if loading { ProgressView().controlSize(.small) }
                    ForEach(issues) { issue in
                        Link(destination: issue.url) {
                            HStack(spacing: 8) {
                                Text(issue.id).font(.caption.monospaced()).foregroundStyle(Ink.purple)
                                Text(issue.title).lineLimit(2).foregroundStyle(Ink.text)
                                Spacer()
                                if let status = issue.status { StatePill(text: status, color: Ink.dim) }
                                Image(systemName: "arrow.up.right").font(.caption2)
                            }.padding(10).background(Ink.surface, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                    }
                    if let problem {
                        HStack { Text(problem); Button("Retry") { retry += 1 } }.font(.caption).foregroundStyle(Ink.dim)
                    }
                }.task(id: [endpoint, String(retry)] + ids) {
                    loading = true
                    problem = nil
                    do {
                        let result = try await LinkedIssueCache.shared.lookup(ids, endpoint: endpoint)
                        guard !Task.isCancelled else { return }
                        issues = result.issues
                        if !result.missing.isEmpty { problem = "Couldn’t read " + result.missing.joined(separator: ", ") }
                    } catch { if !Task.isCancelled { problem = error.localizedDescription } }
                    if !Task.isCancelled { loading = false }
                }
            }
        }
    }
}
