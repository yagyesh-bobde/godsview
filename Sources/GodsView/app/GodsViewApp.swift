import SwiftUI
import GitHubCore

@main
struct GodsViewApp: App {
    @State private var store: Workspace
    @State private var reloading = false
    @State private var reloadError: String?
    @State private var linkTask: Task<Void, Never>?
    @State private var linkedPullRequest: InboxItem?
    @State private var linkError: String?
    #if DEBUG
    @State private var developmentReload = DevelopmentReload()
    #endif

    init() {
        let workspace = Workspace(disk: .standard, preferences: .standard)
        WorkspaceReload.restoreIfRequested(workspace)
        _store = State(initialValue: workspace)
    }
    @State private var showAccounts = false

    @State private var controls = WindowControls()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("GodsView", id: "workspace") {
            VStack(spacing: 0) {
                WorkspaceToolbar(store: store, height: controls.headerHeight)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Workspace toolbar")
                InboxView(store: store, showAccounts: $showAccounts, controls: controls)
            }
                .frame(minWidth: 855, minHeight: 510)
                .foregroundStyle(Ink.text).tint(Ink.blue).preferredColorScheme(.dark)
                .ignoresSafeArea(.container, edges: .top)
                .background(WindowReader(controls: controls))
                .overlay(alignment: .bottom) {
                    if let reloadError {
                        HStack {
                            Text("Couldn’t reload GodsView. " + reloadError)
                            Button("Dismiss") { self.reloadError = nil }
                        }.font(.caption).padding(10).background(Ink.surface, in: RoundedRectangle(cornerRadius: 6)).padding()
                    }
                }
                .sheet(isPresented: $showAccounts) { AccountSheet(store: store) }
                .sheet(item: $store.palette) { mode in
                    SearchPalette(mode: mode, store: store) { controls.toggleFileFocus(store) }
                }
                .onOpenURL(perform: openPullRequestLink)
                .alert("Couldn’t open project", isPresented: Binding(get: { store.local.openError != nil }, set: { if !$0 { store.local.openError = nil } })) {
                    Button("OK", role: .cancel) { store.local.openError = nil }
                } message: { Text(store.local.openError ?? "") }
                .alert("Couldn’t open pull request", isPresented: Binding(get: { linkError != nil }, set: { if !$0 { linkError = nil } })) {
                    Button("OK", role: .cancel) { linkError = nil }
                } message: { Text(linkError ?? "") }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
                    if note.object as? NSWindow === controls.window { store.focusingFile = false }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    if store.reviewingLocal { Task { await store.local.refresh() } }
                    if let checked = store.lastRefresh, Date().timeIntervalSince(checked) > 60 {
                        Task { await store.refresh() }
                    }
                }
                .onAppear {
                    controls.shortcut.action = { toggleLauncher() }
                    controls.shortcut.register()
                }
                #if DEBUG
                .onAppear { developmentReload.observe(reloadDevelopmentBuildIfNeeded) }
                .onDisappear { developmentReload.stop() }
                #endif
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in
                    Task { @MainActor in
                        showLinkedPullRequest()
                        #if DEBUG
                        reloadDevelopmentBuildIfNeeded()
                        #endif
                    }
                }
                .onChange(of: controls.shortcut.registered ? controls.shortcut.binding.title : nil, initial: true) {
                    store.systemSearchLabel = $1
                }

                .task { if store.reviewingLocal { await store.local.refresh() } }
                .task {
                    while !Task.isCancelled {
                        await store.refresh()
                        do { try await Task.sleep(for: .seconds(180)) } catch { return }
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1330, height: 810)
        .commands {
            CommandMenu("Workspace") {
                Button("Open PR Launcher…") { toggleLauncher() }
                Button("Search Workspace…") { store.palette = .global }.keyboardShortcut("k")
                Button("Global Search…") { store.palette = .global }.keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Open Changed File…") { store.palette = .files }.keyboardShortcut("p").disabled(store.selected == nil)
                Button("Choose Commit…") { store.palette = .commits }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(store.selected == nil)
                Button("Compare Local Project…") { store.chooseLocalProject() }
                Button("Show Another Branch…") { store.chooseShownBranch() }.disabled(!store.reviewingLocal)
                Button("Choose Compare Branch…") { store.chooseCompareBranch() }.keyboardShortcut("k", modifiers: [.command, .shift])
                    .disabled(!store.reviewingLocal)
                Button("Refresh Local Changes") { Task { await store.local.refresh() } }.disabled(!store.reviewingLocal || store.local.refreshing)
                Button("Find in File…") {
                    store.review.tab = .code
                    if store.review.singleFile || store.focusingFile {
                        NotificationCenter.default.post(name: .findReviewText, object: nil)
                    } else {
                        store.review.mode = .diff
                        store.review.findOnOpen = true
                        store.review.singleFile = true
                    }
                }.keyboardShortcut("f").disabled(store.review.selectedFile == nil)
                Divider()
                Button("Comment on Selected Lines…") { NotificationCenter.default.post(name: .commentOnSelectedLines, object: nil) }
                    .keyboardShortcut("c", modifiers: [.command, .option]).disabled(store.selected == nil || store.reviewingLocal || store.review.tab != .code)
                Button(store.codeFocused ? "Restore Sidebars" : "Hide Sidebars") { store.review.tab = .code; store.toggleCodeFocus() }
                    .keyboardShortcut("b", modifiers: [.command, .option]).disabled(store.selected == nil || store.focusingFile)
                Button("Toggle Changed Files Sidebar") { store.review.tab = .code; store.toggleTree() }
                    .keyboardShortcut("b").disabled(store.selected == nil)
                Button("Toggle T3 Panel") { store.review.toggleT3() }
                    .keyboardShortcut("l").disabled(store.selected == nil || store.reviewingLocal || store.focusingFile)
                Button("Toggle Pull Requests Sidebar") { store.togglePullRequestSidebar() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(!store.pullRequestSidebarEnabled || store.focusingFile)
                Button("Full-Screen File View") { controls.toggleFileFocus(store) }
                    .keyboardShortcut(.return, modifiers: [.command, .shift]).disabled(store.selected == nil)
                Button("Previous Changed File") { stepFile(-1) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .disabled(store.review.adjacentFile(-1) == nil)
                Button("Next Changed File") { stepFile(1) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .disabled(store.review.adjacentFile(1) == nil)
                Button("Previous Commit") { stepCommit(-1) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(store.review.adjacentCommit(-1) == nil)
                Button("Next Commit") { stepCommit(1) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(store.review.adjacentCommit(1) == nil)
                Divider()
                Button("Increase Code Text Size") { store.stepCodeFontSize(1) }.keyboardShortcut("=", modifiers: .command)
                    .disabled(store.codeFontSize >= CodeTheme.maxFontSize)
                Button("Decrease Code Text Size") { store.stepCodeFontSize(-1) }.keyboardShortcut("-", modifiers: .command)
                    .disabled(store.codeFontSize <= CodeTheme.minFontSize)
                Button("Reset Code Text Size") { store.resetCodeFontSize() }.keyboardShortcut("0", modifiers: .command)
                    .disabled(store.codeFontSize == CodeTheme.defaultFontSize)
                Divider()
                Button("Reload GodsView") { reloadApplication() }.keyboardShortcut("r").disabled(reloading)
                Button("Refresh Inbox") { Task { await store.refresh() } }.disabled(store.refreshing)
                Button("GitHub Accounts…") { showAccounts = true }
            }
        }
        Settings { IntegrationSettings(store: store, shortcut: controls.shortcut).preferredColorScheme(.dark) }
    }

    private func toggleLauncher() {
        controls.launcher.toggle(store: store, open: showPullRequest, canOpen: { controls.window?.attachedSheet == nil })
    }

    private func openPullRequestLink(_ url: URL) {
        guard let link = PullRequestLink(deepLink: url) else { return }
        linkTask?.cancel()
        linkedPullRequest = nil
        linkError = nil
        linkTask = Task {
            do {
                let item = try await store.resolve(link)
                try Task.checkCancellation()
                linkedPullRequest = item
                showLinkedPullRequest()
            } catch {
                if !Task.isCancelled { linkError = error.localizedDescription }
            }
        }
    }

    private func showLinkedPullRequest() {
        guard let item = linkedPullRequest, controls.window?.attachedSheet == nil else { return }
        linkedPullRequest = nil
        showPullRequest(item)
    }

    private func showPullRequest(_ item: InboxItem) {
        if store.focusingFile { controls.toggleFileFocus(store) }
        store.openFromLauncher(item)
        openWindow(id: "workspace")
        NSApp.activate(ignoringOtherApps: true)
        controls.window?.makeKeyAndOrderFront(nil)
    }

    #if DEBUG
    private func reloadDevelopmentBuildIfNeeded() {
        if developmentReload.hasReplacement { reloadApplication() }
    }
    #endif

    private func reloadApplication() {
        guard !reloading, controls.window?.attachedSheet == nil else { return }
        reloading = true
        reloadError = nil
        controls.shortcut.suspend()
        Task {
            do { try await WorkspaceReload.relaunch(store) }
            catch {
                reloadError = error.localizedDescription
                reloading = false
                controls.shortcut.register()
            }
        }
    }

    private func stepFile(_ direction: Int) {
        if let file = store.review.adjacentFile(direction) {
            store.review.tab = .code
            store.review.filter = ""
            store.review.reveal(file.filename)
        }
    }

    private func stepCommit(_ direction: Int) {
        if let commit = store.review.adjacentCommit(direction) { store.review.selectCommit(commit.oid) }
    }
}

private struct AccountSheet: View {
    let store: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    private let command = "gh auth login --hostname github.com --web"

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("GitHub accounts").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !store.accounts.isEmpty {
                ForEach(store.accounts) { account in
                    HStack {
                        Avatar(login: account.login)
                        Text(account.login)
                        Spacer()
                        if store.issues[account.login] != nil {
                            StatePill(text: "Needs attention", color: Ink.blue)
                        } else if account.active {
                            StatePill(text: "CLI default", color: Ink.green)
                        }
                    }
                }
                Divider()
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("Connect an account").font(.headline)
                Text("Run this command in Terminal, finish signing in, then refresh the inbox.").foregroundStyle(Ink.dim)
                HStack {
                    Text(command).font(.caption.monospaced()).textSelection(.enabled)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copied = true
                    } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                        .buttonStyle(.plain).help("Copy sign-in command")
                }.padding(10).background(Ink.surface, in: RoundedRectangle(cornerRadius: 5))
            }
            if !store.issues.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(store.issues.keys.sorted(), id: \.self) { key in
                            Text(key).font(.headline)
                            Text(store.issues[key] ?? "").font(.caption).foregroundStyle(Ink.dim).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 110)
            }
            HStack {
                Link("Get GitHub CLI", destination: URL(string: "https://cli.github.com")!)
                Spacer()
                Button(store.refreshing ? "Refreshing…" : "Refresh accounts") { Task { await store.refresh() } }.disabled(store.refreshing)
            }
        }.padding(24).frame(width: 460).background(Ink.detail).preferredColorScheme(.dark)
    }
}
