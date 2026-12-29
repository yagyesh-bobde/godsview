import SwiftUI

struct InboxView: View {
    @Bindable var store: Workspace
    @Binding var showAccounts: Bool
    let controls: WindowControls

    private var inset: CGFloat { store.focusingFile ? 0 : 8 }

    var body: some View {
        HStack(spacing: 0) {
            if let item = store.selected {
                DetailView(item: item, store: store) { controls.toggleFileFocus(store) }
                    .revealOnAppear().id(item.id).frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity).clipped()
            } else {
                VStack(spacing: 12) {
                    if !store.hasCheckedInbox || (store.items.isEmpty && store.refreshing && store.lastRefresh == nil) { ProgressView("Syncing with GitHub…").controlSize(.small) }
                    else {
                        Image(systemName: "tray").font(.largeTitle).foregroundStyle(Ink.faint)
                        Text(!store.issues.isEmpty && store.items.isEmpty ? "Couldn’t sync the inbox" : store.accounts.isEmpty ? "Connect a GitHub account" : "No pull requests in this view").font(.headline)
                        if store.accounts.isEmpty || !store.issues.isEmpty {
                            Button("GitHub account settings") { showAccounts = true }
                        } else {
                            Button("Search workspace") { store.palette = .global }
                            Button("Compare a local project") { store.chooseLocalProject() }
                        }
                        if store.pullRequestSidebarEnabled && !store.sidebarVisible {
                            Button("Show pull requests") { store.sidebarVisible = true }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.detail)
            }
            // The pull request list sits on the right, and only when Settings turns it on.
            if store.pullRequestSidebarEnabled {
                WorkspacePane(store: store, visible: store.pullRequestSidebarShown, trailing: true) {
                    Sidebar(store: store, showAccounts: $showAccounts)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { store.windowWidth = $0 }
        // One panel floats on the darker window, so the toolbar needs no line under it.
        .clipShape(RoundedRectangle(cornerRadius: inset > 0 ? Radius.card : 0, style: .continuous))
        .overlay { if inset > 0 { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Ink.stroke).allowsHitTesting(false) } }
        .padding(.horizontal, inset).padding(.bottom, inset)
        .background(Ink.ground)
        .onChange(of: store.displayedIDs, initial: true) { _, ids in
            if !ids.contains(store.selection ?? ""), !store.reviewingLocal { store.selection = ids.first }
        }
    }
}
