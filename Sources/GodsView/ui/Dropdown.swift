import AppKit
import SwiftUI

struct DropdownOption: Identifiable {
    let id: String
    let title: String
    let symbol: String?
    let detail: String?
    let selected: Bool
    /// Options that open a sheet wait for the popover to close first.
    let presents: Bool
    let action: () -> Void

    init(_ title: String, icon: String? = nil, id: String? = nil, detail: String? = nil, selected: Bool = false, presents: Bool = false,
         action: @escaping () -> Void) {
        self.id = id ?? title
        self.title = title
        self.symbol = icon
        self.detail = detail
        self.selected = selected
        self.presents = presents
        self.action = action
    }
}

struct Dropdown<Trigger: View>: View {
    var width: CGFloat = 236
    var edge: Edge = .bottom
    /// Bordered triggers read as buttons (toolbar actions); plain ones as inline menus (titles).
    var bordered = false
    var compact = false
    var showsChevron = true
    let options: () -> [DropdownOption]
    @ViewBuilder let label: () -> Trigger
    @State private var open = false
    @State private var hovered = false
    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                label()
                if showsChevron { DiffIcon.down.label(size: 14).foregroundStyle(Ink.dim) }
            }
            .padding(.horizontal, bordered ? 8 : 4)
            .frame(minHeight: compact ? 24 : 28)
            .background(Color.white.opacity(open ? 0.085 : (hovered ? 0.065 : (bordered ? 0.035 : 0))),
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .background {
            let choices = open ? options() : []
            DropdownAnchor(open: $open, width: width, height: CGFloat(min(10, choices.count)) * 30 + 8, edge: edge) {
                DropdownList(options: choices) { option in
                    open = false
                    guard let option else { return }
                    // A sheet must be presented after the menu window has relinquished focus.
                    if option.presents { DispatchQueue.main.async { option.action() } }
                    else { option.action() }
                }
            }
        }
    }
}

private struct DropdownAnchor<Content: View>: NSViewRepresentable {
    @Binding var open: Bool
    let width: CGFloat
    let height: CGFloat
    let edge: Edge
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ anchor: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.dismiss = { open = false }
        guard open, let window = anchor.window else { coordinator.close(); return }
        coordinator.show(anchor: anchor, parent: window, width: width, height: height, edge: edge, content: content())
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.close() }

    @MainActor final class Coordinator {
        var dismiss: (() -> Void)?
        private var panel: DropdownPanel?
        private var mouseMonitor: Any?
        private var deactivate: NSObjectProtocol?

        func show(anchor: NSView, parent: NSWindow, width: CGFloat, height: CGFloat, edge: Edge, content: Content) {
            // Keep one hosting view alive for the duration of the menu's keyboard interaction.
            guard panel == nil, let screen = parent.screen else { return }
            let bounds = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let available = screen.visibleFrame.insetBy(dx: 6, dy: 6)
            let width = min(width, available.width), height = min(height, available.height)
            let below = bounds.minY - height - 4, above = bounds.maxY + 4
            let y = edge == .top || below < available.minY ? above : below
            let frame = NSRect(x: min(max(available.minX, bounds.minX), available.maxX - width),
                               y: min(max(available.minY, y), available.maxY - height), width: width, height: height)
            let panel = DropdownPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: content.preferredColorScheme(.dark))
            self.panel = panel
            parent.addChildWindow(panel, ordered: .above)
            panel.makeKeyAndOrderFront(nil)
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self, weak panel, weak anchor] event in
                if event.type == .keyDown {
                    if event.keyCode == 53 { self?.requestClose(); return nil }
                    return event
                }
                if event.window !== panel,
                   !(event.window === anchor?.window && anchor.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } == true) {
                    self?.requestClose()
                }
                return event
            }
            deactivate = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.requestClose() }
            }
        }

        private func requestClose() {
            close()
            dismiss?()
        }

        func close() {
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor); self.mouseMonitor = nil }
            if let deactivate { NotificationCenter.default.removeObserver(deactivate); self.deactivate = nil }
            if let panel {
                let parent = panel.parent
                parent?.removeChildWindow(panel)
                panel.orderOut(nil)
                if NSApp.isActive { parent?.makeKey() }
                self.panel = nil
            }
        }
    }
}

private final class DropdownPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct DropdownList: View {
    let options: [DropdownOption]
    let finish: (DropdownOption?) -> Void
    @State private var cursor: String?
    @FocusState private var focused: Bool
    @State private var prefix = ""
    @State private var typedAt = Date.distantPast

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(options) { option in
                        Button { finish(option) } label: {
                            HStack(spacing: 9) {
                                if let symbol = option.symbol {
                                    Image(systemName: symbol).frame(width: 14).foregroundStyle(Ink.dim)
                                }
                                Text(option.title).lineLimit(1)
                                Spacer(minLength: 3)
                                if option.selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.dim) }
                                if let detail = option.detail {
                                    Text(detail).font(.system(size: 12, design: .monospaced)).foregroundStyle(Ink.dim)
                                }
                            }.font(.system(size: 13))
                                .padding(.horizontal, 10).frame(height: 30)
                                .background(cursor == option.id ? Ink.selection : .clear,
                                            in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).focusable(false)
                            .accessibilityAddTraits(option.selected ? .isSelected : [])
                            .onHover { if $0 { cursor = option.id } }
                            .id(option.id)
                    }
                }.padding(4)
            }
            .foregroundStyle(Color(nsColor: CodeTheme.headerText))
            .background(Ink.floating, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Ink.stroke) }
            .focusable().focused($focused).focusEffectDisabled()
            .onAppear {
                focused = true
                cursor = options.first(where: \.selected)?.id ?? options.first?.id
            }
            .onChange(of: cursor) { _, id in if let id { scroll.scrollTo(id) } }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(keys: [.return, .space]) { _ in
                if let option = options.first(where: { $0.id == cursor }) { finish(option) }
                return .handled
            }
            .onKeyPress(characters: .alphanumerics) { key in
                guard key.modifiers.intersection([.command, .control, .option]).isEmpty else { return .ignored }
                if Date.now.timeIntervalSince(typedAt) > 0.7 { prefix = "" }
                prefix += key.characters.lowercased()
                typedAt = .now
                if let option = options.first(where: { $0.title.lowercased().hasPrefix(prefix) }) { cursor = option.id }
                return .handled
            }
            .onExitCommand { finish(nil) }
        }
    }

    private func move(_ step: Int) {
        guard !options.isEmpty else { return }
        let index = options.firstIndex { $0.id == cursor } ?? (step > 0 ? -1 : 0)
        cursor = options[(index + step + options.count) % options.count].id
    }
}

struct DropdownField: View {
    let title: String
    let value: String
    let options: () -> [DropdownOption]

    var body: some View {
        LabeledContent(title) {
            Dropdown(width: 300, options: options) {
                Text(value).lineLimit(1).truncationMode(.middle)
            }
            .background(Ink.field, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .accessibilityLabel(title + ", " + value)
        }
    }
}
