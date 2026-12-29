import SwiftUI
import GitHubCore

struct WorkspaceToolbar: View {
    @Bindable var store: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let height: CGFloat
    @AppStorage("t3MCPEnabled") private var t3Enabled = false
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 12) {
                navigation
                Spacer(minLength: 8)
                actions(compact: geometry.size.width < 1120)
                    .fixedSize()
            }
            .frame(height: geometry.size.height)
            .padding(.trailing, 14)
            .background(WindowDragSurface())
        }
        .frame(height: height)
        .background(Ink.ground)
    }

    private func actions(compact: Bool) -> some View {
        HStack(spacing: 6) {
            if store.selected != nil && !store.reviewingLocal && store.review.tab != .discussion {
                if !compact {
                    Button { store.review.sheet = .comment } label: { Label { Text("Comment") } icon: { DiffIcon.message.label() } }
                        .buttonStyle(ReviewButtonStyle(tone: .secondary)).fixedSize()
                        .help("Comment on this pull request")
                    if !store.focusingFile { t3Menu }
                } else {
                    Dropdown(bordered: true, options: {
                        [DropdownOption("Comment", icon: "text.bubble", presents: true) { store.review.sheet = .comment }]
                            + aiActions
                    }) { Text("Actions").font(.system(size: 12.5, weight: .medium)) }.fixedSize()
                }
                WorkspaceRule(vertical: true).frame(height: 16).padding(.horizontal, 4)
            }
            toolIcon("magnifyingglass", "Search workspace (⌘K)") { store.palette = .global }
            if let item = store.selected, item.local == nil {
                toolIcon(store.saved.contains(item.id) ? "bookmark.fill" : "bookmark", "Toggle saved pull request") { store.toggleSaved(item) }
                Link(destination: item.pr.url) { DiffIcon.externalLink.label() }
                    .buttonStyle(IconButtonStyle()).help("Open on GitHub").accessibilityLabel("Open on GitHub")
                if !store.focusingFile && store.review.tab == .code {
                    WorkspaceRule(vertical: true).frame(height: 16).padding(.horizontal, 4)
                    toolIcon(store.review.headerCollapsed ? "chevron.down" : "chevron.up",
                             store.review.headerCollapsed ? "Expand PR header" : "Collapse PR header") {
                        store.review.toggleHeader()
                    }
                }
            }
            if store.pullRequestSidebarEnabled {
                Button(action: store.togglePullRequestSidebar) { Image(systemName: "sidebar.right") }
                    .buttonStyle(IconButtonStyle(active: store.pullRequestSidebarShown))
                    .disabled(store.focusingFile)
                    .help("Toggle pull requests sidebar (⇧⌘B)").accessibilityLabel("Toggle pull requests sidebar")
            }
        }.font(.system(size: 13))
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { store.review.tab = .code; store.toggleTree() } label: { DiffIcon.panelRight.label(size: 16) }
                    .buttonStyle(IconButtonStyle(active: false))
                    .disabled(store.selected == nil)
                    .help("Toggle changed files sidebar (⌘B)").accessibilityLabel("Toggle changed files sidebar")
                HStack(spacing: 0) {
                    Text("Gods").fontWeight(.medium)
                    Text("View").foregroundStyle(Ink.dim)
                }.font(.system(size: 14)).tracking(-0.2).fixedSize().allowsHitTesting(false)
            }
            // Leave room for the standard close, minimize and zoom buttons.
            .padding(.leading, 84)
            if let item = store.selected {
                Group {
                    if let local = item.local { projectMenu(local) } else { contextMenu(item) }
                }.padding(.leading, 12)
            }
        }.foregroundStyle(Ink.text)
    }

    private var t3Status: T3Status { T3Status.current(enabled: t3Enabled) }

    /// Always visible, so people can find T3. Until it is set up, it opens Settings and
    /// carries a small "Set up" badge instead of the menu.
    @ViewBuilder private var t3Menu: some View {
        if t3Status == .ready {
            let open = store.review.t3PanelOpen
            Button(action: store.review.toggleT3) {
                Label("Ask T3", systemImage: "sparkles")
            }
            .buttonStyle(ReviewButtonStyle(tone: open ? .secondary : .ghost)).fixedSize()
            .help(open ? "Hide the T3 panel (⌘L)" : "Ask T3 about this pull request (⌘L)")
            .accessibilityValue(open ? "Panel shown" : "Panel hidden")
        } else {
            Button { openSettings() } label: {
                HStack(spacing: 6) {
                    Label("Ask T3", systemImage: "sparkles")
                    Text("Set up").font(.system(size: 10, weight: .medium)).foregroundStyle(Ink.amber)
                        .padding(.horizontal, 5).frame(height: 16)
                        .background(Ink.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }
            .buttonStyle(ReviewButtonStyle(tone: .secondary)).fixedSize()
            .help(t3Status == .notInstalled ? "Install T3 Code’s t3 command, then turn it on in Settings"
                  : "Turn on T3 in Settings to ask questions and start reviews")
            .accessibilityLabel("Ask T3, set up in Settings")
        }
    }

    private var aiActions: [DropdownOption] {
        guard !store.focusingFile else { return [] }
        guard t3Status == .ready else {
            return [DropdownOption("Set up T3…", icon: "sparkles") { openSettings() }]
        }
        return [
            DropdownOption(store.review.t3PanelOpen ? "Hide T3 panel" : "Ask T3", icon: "sparkles", action: store.review.toggleT3),
            DropdownOption("Start T3 review", icon: "text.magnifyingglass") { store.review.openT3(.review) }
        ]
    }

    private func projectMenu(_ local: LocalDiff) -> some View {
        Dropdown(width: 320, compact: true, options: {
            LocalProjects.all().map { project in
                DropdownOption(project.name, icon: "folder", id: project.id, selected: project.folder == local.folder) {
                    Task { await store.openLocalProject(project.folder) }
                }
            } + [DropdownOption("Other folder…", icon: "folder.badge.plus", presents: true) { store.chooseLocalProject() }]
        }) {
            HStack(spacing: 7) {
                Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(Ink.dim)
                Text(local.name).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 260, alignment: .leading).fixedSize(horizontal: true, vertical: false)
            }
        }
        .help(local.folder)
        .accessibilityLabel("Choose project, \(local.name)")
    }

    private func contextMenu(_ item: InboxItem) -> some View {
        let repo = item.pr.repository.nameWithOwner
        let name = repo.split(separator: "/").last.map(String.init) ?? repo
        let initials = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(2).compactMap(\.first)
        return HStack(spacing: 7) {
            Text(String(initials).uppercased()).font(.system(size: 9.5, weight: .medium, design: .default))
                .foregroundStyle(Ink.dim).padding(.horizontal, 4).frame(minWidth: 22, minHeight: 22)
                .background(Ink.selection, in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                .accessibilityHidden(true)
            Text(name).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Ink.dim)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 160, alignment: .leading).fixedSize(horizontal: true, vertical: false).help(repo)
            Text("/").font(.system(size: 13.5)).foregroundStyle(Ink.faint.opacity(0.65))
            Dropdown(width: 448, compact: true, options: {
                store.scoped.filter { $0.pr.repository.nameWithOwner == repo }.map { candidate in
                    DropdownOption("#\(candidate.pr.number)  \(candidate.pr.title)", icon: "arrow.triangle.pull",
                                   id: candidate.id, selected: candidate.id == item.id) {
                        if store.visible.contains(where: { $0.id == candidate.id }) { store.selection = candidate.id }
                        else { store.open(candidate) }
                    }
                }
            }) {
                Text("#\(item.pr.number)").font(.system(size: 12, weight: .medium)).foregroundStyle(item.pr.stateColor)
            }
            .help("\(repo) #\(item.pr.number) · \(item.pr.title)")
            .accessibilityLabel("Choose pull request, \(item.pr.title)")
        }
    }
}
