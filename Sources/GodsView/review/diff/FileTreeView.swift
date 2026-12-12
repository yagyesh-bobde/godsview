import AppKit
import GitHubCore
import SwiftUI

struct FileTreeView: View {
    @Bindable var review: ReviewSession
    let viewed: ViewedFiles
    let item: InboxItem
    let client: GitHubClient
    let openSearch: () -> Void
    let width: CGFloat
    @AppStorage("hideViewedFiles") private var hideViewed = false
    @State private var collapsed = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text("Files").font(.system(size: CodeTheme.fileLabelSize, weight: .medium))
                    .foregroundStyle(Color(nsColor: CodeTheme.headerText))
                Spacer()
                if let count = review.snapshot?.files.count {
                    Text("\(count)").font(.custom("Menlo", size: CodeTheme.fileActionSize))
                        .foregroundStyle(Color(nsColor: CodeTheme.mutedText))
                }
                diffToolIcon(collapsed.isEmpty ? .collapse : .expand,
                             collapsed.isEmpty ? "Collapse folders" : "Expand folders", size: 24) {
                    if collapsed.isEmpty { collapsed = Set((review.snapshot?.tree ?? []).filter { $0.file == nil }.map(\.path)) }
                    else { collapsed.removeAll() }
                }
                diffToolIcon(.search, "Quick open file (⌘P)", size: 24, action: openSearch)
            }.padding(.leading, 12).padding(.trailing, 6).frame(height: 36)
            HStack(spacing: 6) {
                DiffIcon.filter.label(size: 12).foregroundStyle(Color(nsColor: CodeTheme.mutedText))
                TextField("Filter files…", text: $review.filter).textFieldStyle(.plain).accessibilityLabel("Filter file paths")
            }
            .font(.system(size: CodeTheme.fileLabelSize))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            .padding(.horizontal, 8).padding(.bottom, 6)
            GroupingPicker(selection: $review.grouping)
                .padding(.horizontal, 8).padding(.bottom, 6)
            if review.grouping == .ai {
                AIGroupStatus(groups: review.aiGroups, count: review.snapshot?.files.count ?? 0) {
                    review.groupWithAI(item)
                }
                .padding(.horizontal, 10).padding(.bottom, 6)
            }
            Toggle("Hide viewed files", isOn: $hideViewed)
                .toggleStyle(.checkbox).controlSize(.small)
                .font(.system(size: CodeTheme.fileActionSize))
                .foregroundStyle(Color(nsColor: CodeTheme.mutedText))
                .padding(.horizontal, 10).padding(.bottom, 6)
            Color(nsColor: CodeTheme.headerRule).frame(height: 1)
            FileTreeList(snapshot: review.snapshot, filter: review.filter, collapsed: collapsed,
                         path: review.path, reveal: review.revealRequest, follow: review.treeFollowRequest,
                         viewed: viewed.files, pending: viewed.pending, hideViewed: hideViewed, narrow: width < 240) { row in
                if row.file != nil { review.reveal(row.path) }
                else if !collapsed.insert(row.path).inserted { collapsed.remove(row.path) }
            } markViewed: { paths in
                review.setViewed(true, paths: paths, item: item, client: client)
            }
        }
        .background(.black)
        .onChange(of: review.revealRequest) {
            guard let path = review.path else { return }
            collapsed = collapsed.filter { !path.hasPrefix($0 + "/") }
            for key in review.snapshot?.sectionKeys(of: path) ?? [] { collapsed.remove(key) }
        }
    }
}

/// A fixed-height table so moving the active highlight never remeasures the file list.
private struct FileTreeList: NSViewRepresentable {
    let snapshot: ReviewSnapshot?
    let filter: String
    let collapsed: Set<String>
    let path: String?
    let reveal: Int
    let follow: Int
    let viewed: [String: Bool]
    let pending: Set<String>
    let hideViewed: Bool
    let narrow: Bool
    let activate: (FileTreeRow) -> Void
    let markViewed: ([String]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> FileTreeScrollView {
        let scroll = FileTreeScrollView()
        let table = FileTreeTable()
        let column = NSTableColumn(identifier: .init("path"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 30
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Changed files")
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.target = context.coordinator
        table.action = #selector(Coordinator.click(_:))
        table.activateRow = { [weak coordinator = context.coordinator] in coordinator?.activate($0) }
        table.folderMenu = { [weak coordinator = context.coordinator] in coordinator?.folderMenu(at: $0) }

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: FileTreeScrollView, context: Context) {
        guard let table = scroll.documentView as? FileTreeTable else { return }
        context.coordinator.update(self, table: table, scroll: scroll)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var state: FileTreeList?
        private var rows: [FileTreeRow] = []
        private var fileRows: [String: Int] = [:]
        private var lastReveal: Int?

        func update(_ next: FileTreeList, table: FileTreeTable, scroll: FileTreeScrollView) {
            let previous = state
            state = next
            let replaced = previous?.snapshot !== next.snapshot
            let viewedChanged = previous?.viewed != next.viewed
            if previous == nil || replaced || previous?.filter != next.filter || previous?.collapsed != next.collapsed ||
                previous?.hideViewed != next.hideViewed || (next.hideViewed && viewedChanged) {
                rows = FileTreeRow.visible(next.snapshot?.tree ?? [], filter: next.filter, collapsed: next.collapsed,
                                           hiding: next.hideViewed ? next.viewed : [:])
                fileRows.removeAll(keepingCapacity: true)
                for (index, row) in rows.enumerated() where row.file != nil { fileRows[row.path] = index }
                scroll.emptyMessage.stringValue = next.hideViewed
                    ? (next.filter.isEmpty ? "All files viewed" : "No matching unviewed files")
                    : "No matching paths"
                scroll.emptyMessage.isHidden = !rows.isEmpty || (next.filter.isEmpty &&
                    (!next.hideViewed || next.snapshot?.tree.isEmpty != false))
                table.reloadData()
            }
            if viewedChanged || previous?.narrow != next.narrow {
                table.enumerateAvailableRowViews { view, row in
                    if let view = view as? FileTreeCell, rows.indices.contains(row) { configure(view, row: row) }
                }
            } else if previous?.path != next.path {
                for path in [previous?.path, next.path].compactMap({ $0 }) {
                    guard let row = fileRows[path],
                          let cell = table.rowView(atRow: row, makeIfNecessary: false) as? FileTreeCell else { continue }
                    configure(cell, row: row)
                }
            }
            guard let path = next.path, let row = fileRows[path] else { return }
            let explicit = replaced || lastReveal != next.reveal
            lastReveal = next.reveal
            let completedDiffScroll = previous?.follow != next.follow && !scroll.recentlyScrolled
            let rect = table.rect(ofRow: row)
            guard !table.visibleRect.contains(rect) else { return }
            if explicit {
                // Center long jumps so the row remains visible if the PR header unfolds.
                let clip = scroll.contentView
                var destination = clip.bounds
                destination.origin.y = rect.midY - destination.height / 2
                clip.scroll(to: clip.constrainBoundsRect(destination).origin)
                scroll.reflectScrolledClipView(clip)
            } else if completedDiffScroll {
                table.scrollRowToVisible(row)
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let id = NSUserInterfaceItemIdentifier("fileTreeRow")
            let view = tableView.makeView(withIdentifier: id, owner: self) as? FileTreeCell ?? FileTreeCell()
            view.identifier = id
            view.activate = { [weak self] in self?.activate(row) }
            configure(view, row: row)
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { nil }

        private func configure(_ view: FileTreeCell, row index: Int) {
            guard let state else { return }
            let row = rows[index]
            let viewedInSection = row.section.map { $0.paths.count { state.viewed[$0] == true } } ?? 0
            view.configure(row, current: row.file != nil && row.path == state.path,
                           seen: state.viewed[row.path] == true, collapsed: state.filter.isEmpty && state.collapsed.contains(row.path),
                           narrow: state.narrow, viewedInSection: viewedInSection)
        }

        @objc func click(_ sender: NSTableView) { activate(sender.clickedRow) }
        func activate(_ row: Int) {
            guard rows.indices.contains(row) else { return }
            state?.activate(rows[row])
        }

        func folderMenu(at index: Int) -> NSMenu? {
            guard let state, rows.indices.contains(index), rows[index].file == nil else { return nil }
            let section = rows[index].section
            let prefix = rows[index].path + "/"
            // Use the PR's viewed paths so the action includes descendants hidden by the tree filters.
            let paths = section?.paths.filter { state.viewed[$0] != nil } ?? state.viewed.keys.filter { $0.hasPrefix(prefix) }
            let unviewed = paths.filter { state.viewed[$0] == false }.sorted()
            let menu = NSMenu()
            menu.autoenablesItems = false
            let mark = menu.addItem(withTitle: section == nil ? "Mark Folder as Viewed" : "Mark Section as Viewed",
                                    action: #selector(markFolderViewed(_:)), keyEquivalent: "")
            mark.target = self
            mark.representedObject = unviewed
            mark.isEnabled = !unviewed.isEmpty && state.pending.isDisjoint(with: paths)
            return menu
        }

        @objc private func markFolderViewed(_ sender: NSMenuItem) {
            if let paths = sender.representedObject as? [String] { state?.markViewed(paths) }
        }
    }
}

private final class FileTreeScrollView: NSScrollView {
    let emptyMessage = NSTextField(labelWithString: "No matching paths")
    private var lastWheelEvent: ContinuousClock.Instant?
    var recentlyScrolled: Bool {
        NSEvent.pressedMouseButtons != 0 || (lastWheelEvent.map { $0.duration(to: .now) < .milliseconds(180) } ?? false)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        emptyMessage.font = .systemFont(ofSize: CodeTheme.fileActionSize)
        emptyMessage.textColor = NSColor(Ink.dim)
        emptyMessage.isHidden = true
        addSubview(emptyMessage)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let size = emptyMessage.intrinsicContentSize
        emptyMessage.frame = NSRect(x: 8, y: isFlipped ? 8 : bounds.height - size.height - 8,
                                    width: size.width, height: size.height)
    }

    override func scrollWheel(with event: NSEvent) {
        lastWheelEvent = .now
        super.scrollWheel(with: event)
        (documentView as? FileTreeTable)?.refreshHover()
    }
}

private final class FileTreeTable: NSTableView {
    var activateRow: ((Int) -> Void)?
    var folderMenu: ((Int) -> NSMenu?)?
    private var hoverArea: NSTrackingArea?
    private(set) var hoveredRow = -1 {
        didSet {
            if hoveredRow != oldValue {
                for row in [oldValue, hoveredRow] where row >= 0 && row < numberOfRows {
                    rowView(atRow: row, makeIfNecessary: false)?.needsDisplay = true
                }
            }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        folderMenu?(row(at: convert(event.locationInWindow, from: nil))) ?? super.menu(for: event)
    }

    override func keyDown(with event: NSEvent) {
        if selectedRow >= 0, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           [36, 49, 76].contains(event.keyCode) {
            activateRow?(selectedRow)
        } else {
            super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if hoverArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
                                      owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hoveredRow = row(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredRow = -1
    }

    func refreshHover() {
        guard let window, window.isKeyWindow else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hoveredRow = visibleRect.contains(point) ? row(at: point) : -1
    }
}

private final class FileTreeCell: NSTableRowView {
    override var needsUpdateConstraints: Bool { get { false } set {} }
    var activate: (() -> Void)?
    private var row: FileTreeRow?
    private var current = false
    private var seen = false
    private var collapsed = false
    private var narrow = false
    private var viewedInSection = 0

    func configure(_ row: FileTreeRow, current: Bool, seen: Bool, collapsed: Bool, narrow: Bool, viewedInSection: Int = 0) {
        self.row = row
        self.current = current
        self.seen = seen
        self.collapsed = collapsed
        self.narrow = narrow
        self.viewedInSection = viewedInSection
        if let section = row.section {
            toolTip = section.detail
            setAccessibilityLabel("\(section.layer == nil ? "Section" : "Part") \(row.name), \(section.paths.count) files, \(viewedInSection) viewed")
            setAccessibilityValue(collapsed ? "Collapsed" : "Expanded")
            needsDisplay = true
            return
        }
        toolTip = row.path
        let change = switch row.file?.status {
        case "added": "added"
        case "removed": "deleted"
        case "renamed": "renamed"
        default: "modified"
        }
        setAccessibilityLabel(row.file == nil ? "Folder " + row.name : "\(row.name), \(change)" + (seen ? ", viewed" : ""))
        setAccessibilityValue(row.file == nil ? (collapsed ? "Collapsed" : "Expanded") : (current ? "Current file" : nil))
        needsDisplay = true
    }

    override func accessibilityPerformPress() -> Bool {
        guard let activate else { return false }
        activate()
        return true
    }

    override func drawSelection(in dirtyRect: NSRect) {}

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let table = superview as? FileTreeTable
        let hovered = table.map { $0.row(for: self) == $0.hoveredRow } ?? false
        let focused = isSelected && window?.firstResponder === table
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 0.5), xRadius: 6, yRadius: 6)
        if current {
            CodeTheme.color(0x1F1F1F).setFill()
            shape.fill()
        } else if hovered || focused {
            NSColor(white: 1, alpha: focused ? 0.09 : 0.04).setFill()
            shape.fill()
        }

        if let section = row.section {
            drawSection(section, hovered: hovered || focused)
            return
        }
        let leading = 9 + CGFloat(row.depth) * (narrow ? 11 : 16)
        if let file = row.file {
            let (icon, color) = seen ? (DiffIcon.check, UInt32(0x07C480)) : fileIcon(for: row.name)
            drawIcon(icon, x: leading + 12, size: 16, ink: color)
            let (letter, tint) = switch file.status {
            case "added": ("A", CodeTheme.treeAdded)
            case "removed": ("D", CodeTheme.treeRemoved)
            case "renamed": ("R", CodeTheme.treeRenamed)
            default: ("M", CodeTheme.treeModified)
            }
            drawText(row.name, x: leading + 32, width: bounds.width - leading - 55,
                     font: .systemFont(ofSize: CodeTheme.fileLabelSize),
                     color: seen ? CodeTheme.mutedText : tint, truncation: .byTruncatingMiddle)
            drawText(letter, x: bounds.width - 20, width: 10, font: CodeTheme.font(size: CodeTheme.fileActionSize),
                     color: tint, truncation: .byClipping)
        } else {
            drawIcon(collapsed ? .right : .down, x: leading, size: 16, ink: 0xA1A1A1)
            drawText(row.name, x: leading + 20, width: bounds.width - leading - 44,
                     font: .systemFont(ofSize: CodeTheme.fileLabelSize),
                     color: CodeTheme.headerText, truncation: .byTruncatingTail)
            CodeTheme.treeModified.withAlphaComponent(0.45).setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.width - 18, y: (bounds.height - 6) / 2, width: 6, height: 6)).fill()
        }
    }

    /// A section header: fold chevron, a dot in the section's color, its name, and how many
    /// of its files are viewed. A part inside a section is indented, with a ring for its dot.
    private func drawSection(_ section: FileSection, hovered: Bool) {
        let part = section.layer != nil
        let leading: CGFloat = part ? 25 : 9
        if !current && !hovered && !part {
            NSColor(white: 1, alpha: 0.025).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 0.5), xRadius: 6, yRadius: 6).fill()
        }
        drawIcon(collapsed ? .right : .down, x: leading, size: 16, ink: 0xA1A1A1)
        let dot = NSRect(x: leading + 21, y: (bounds.height - 8) / 2, width: 8, height: 8)
        CodeTheme.color(section.group.tint).set()
        if part {
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ring.stroke()
        } else {
            NSBezierPath(ovalIn: dot).fill()
        }
        let total = section.paths.count
        let done = viewedInSection == total
        let count = viewedInSection > 0 ? "\(viewedInSection)/\(total)" : "\(total)"
        let countFont = CodeTheme.font(size: CodeTheme.fileActionSize)
        let countWidth = ceil((count as NSString).size(withAttributes: [.font: countFont]).width)
        drawText(count, x: bounds.width - 14 - countWidth, width: countWidth + 2, font: countFont,
                 color: done ? CodeTheme.additionStat : CodeTheme.mutedText, truncation: .byClipping)
        let titleX = dot.maxX + 8
        drawText(row?.name ?? "", x: titleX, width: bounds.width - titleX - countWidth - 24,
                 font: .systemFont(ofSize: CodeTheme.fileLabelSize, weight: part ? .medium : .semibold),
                 color: done ? CodeTheme.mutedText : CodeTheme.headerText, truncation: .byTruncatingTail)
    }

    private func fileIcon(for name: String) -> (DiffIcon, UInt32) {
        switch (name as NSString).pathExtension.lowercased() {
        case "md", "markdown", "mdx": (.markdown, 0x5ECC71)
        case "ts", "mts", "cts": (.typescript, 0x69B1FF)
        case "tsx", "jsx": (.react, 0x68CDF2)
        case "js", "mjs", "cjs": (.javascript, 0xFFD452)
        case "json", "jsonc": (.json, 0xFFA359)
        case "swift": (.swift, 0xFFA359)
        case "png", "jpg", "jpeg", "webp", "gif", "avif", "ico", "svg": (.image, 0xFF678D)
        case "py": (.python, 0x68CDF2)
        case "yml", "yaml": (.yml, 0xFF6762)
        default: (.document, 0xADADB1)
        }
    }

    private func drawIcon(_ icon: DiffIcon, x: CGFloat, size: CGFloat, ink: UInt32) {
        icon.image(size: size, ink: ink)
            .draw(in: NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawText(_ text: String, x: CGFloat, width: CGFloat, font: NSFont, color: NSColor, truncation: NSLineBreakMode) {
        guard width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = truncation
        let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let height = ceil(font.ascender - font.descender + font.leading)
        string.draw(in: NSRect(x: x, y: ((bounds.height - height) / 2).rounded(), width: width, height: height))
    }
}

/// Folders, Type or AI: how the tree and the diff order the changed files.
private struct GroupingPicker: View {
    @Binding var selection: FileGrouping

    var body: some View {
        HStack(spacing: 2) {
            ForEach(FileGrouping.allCases, id: \.self) { option in
                Button { selection = option } label: {
                    HStack(spacing: 4) {
                        if option == .ai { Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold)) }
                        Text(option.rawValue)
                    }
                    .font(.system(size: CodeTheme.fileActionSize, weight: selection == option ? .semibold : .regular))
                    .foregroundStyle(Color(nsColor: selection == option ? CodeTheme.headerText : CodeTheme.mutedText))
                    .frame(maxWidth: .infinity).frame(height: 24)
                    .background(selection == option ? Color.white.opacity(0.09) : .clear,
                                in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Self.help(option))
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Group files by")
    }

    private static func help(_ option: FileGrouping) -> String {
        switch option {
        case .folders: "Show files by folder"
        case .kind: "Group files by type: payments and auth, logic, libraries, build, CI and more, most important first"
        case .ai: "Ask T3 to group files by feature, riskiest first"
        }
    }
}

/// What T3 is doing with the AI grouping, and the button that starts it.
private struct AIGroupStatus: View {
    let groups: AIFileGroups
    let count: Int
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch groups.phase {
            case .idle:
                Button(action: start) { Label("Ask T3 to group \(count) files", systemImage: "sparkles") }
                    .buttonStyle(ActionButtonStyle(kind: .secondary, height: ControlSize.small))
                note("Showing Type groups until T3 answers.")
            case .running:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    note("T3 is reading the files. Showing Type groups for now.")
                }
            case .done:
                HStack(spacing: 6) {
                    note("Grouped by T3")
                    Spacer(minLength: 4)
                    Button("Regroup", action: start).buttonStyle(.link).font(.system(size: CodeTheme.fileActionSize))
                }
            case .failed(let message):
                Text(message).font(.system(size: CodeTheme.fileActionSize)).foregroundStyle(Ink.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Button("Try again", action: start).buttonStyle(.link).font(.system(size: CodeTheme.fileActionSize))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: CodeTheme.fileActionSize)).foregroundStyle(Color(nsColor: CodeTheme.mutedText))
            .fixedSize(horizontal: false, vertical: true)
    }
}
