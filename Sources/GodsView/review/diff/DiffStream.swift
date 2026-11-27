import AppKit
import SwiftUI
import CoreText
import GitHubCore

/// Prefix sums map a table row to a file and local line without duplicating the patches.
/// Each file is a header row, its lines, and (except the last file) one empty gap row that
/// separates it from the next file. Every row keeps the same fixed height for fast scrolling.
struct DiffRows {
    let starts: [Int]
    let count: Int

    init(_ snapshot: ReviewSnapshot, collapsed: Set<String>) {
        var total = 0
        let last = snapshot.files.count - 1
        starts = snapshot.files.indices.map { index in
            let start = total
            total += 1
            // Collapsed headers stack directly; their divider separates them.
            if !collapsed.contains(snapshot.files[index].filename) {
                total += max(1, snapshot.lines[index].count)
                if index < last { total += 1 }
            }
            return start
        }
        count = total
    }

    /// The blank spacer row that ends an expanded file, before the next file's header.
    func isGap(_ row: Int) -> Bool {
        guard let file = location(row)?.file, file + 1 < starts.count else { return false }
        return row == starts[file + 1] - 1 && row != starts[file]
    }

    func location(_ row: Int) -> (file: Int, line: Int)? {
        guard row >= 0, row < count else { return nil }
        var low = 0, high = starts.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if starts[mid] <= row { low = mid } else { high = mid }
        }
        return (low, row - starts[low] - 1)
    }
}

struct DiffStream: NSViewRepresentable {
    let snapshot: ReviewSnapshot
    let review: ReviewSession
    let collapsed: Set<String>
    let viewed: ViewedFiles
    let viewedVersion: Int
    let reveal: Int
    let fontSize: CGFloat
    let item: InboxItem
    let client: GitHubClient
    /// Height of the PR header and diff controls drawn over the top of the diff. The diff
    /// scrolls underneath them, so the window never re-lays out while reading.
    var chrome: CGFloat = 0
    /// The part of `chrome` (the PR header) that scrolls away with the diff, like a page header.
    var foldable: CGFloat = 0

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = DiffScrollView()
        scroll.drawsBackground = true
        scroll.backgroundColor = CodeTheme.background
        scroll.hasVerticalScroller = true
        // Long lines wrap, so the diff never scrolls sideways.
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        let table = DiffTable()
        let column = NSTableColumn(identifier: .init("patch"))
        column.resizingMask = []
        column.maxWidth = .greatestFiniteMagnitude
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.columnAutoresizingStyle = .noColumnAutoresizing
        // The pinned header copies a header row, so the table's nominal row height is the header's.
        table.rowHeight = CodeTheme.fileHeaderHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.allowsMultipleSelection = true
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        scroll.documentView = table
        context.coordinator.attach(table, scroll: scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.item = item
        context.coordinator.client = client
        context.coordinator.viewed = viewed
        context.coordinator.setChrome(chrome, foldable: foldable)
        context.coordinator.update(snapshot, review: review, collapsed: collapsed, reveal: reveal, fontSize: fontSize)
        context.coordinator.updateHeaders(version: viewedVersion)
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: Coordinator) { coordinator.detach() }

    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        var item: InboxItem?
        var client: GitHubClient?
        var viewed: ViewedFiles?
        private var viewedVersion = -1
        private weak var table: DiffTable?
        private weak var scroll: DiffScrollView?
        private var snapshot: ReviewSnapshot?
        private var review: ReviewSession?
        private var rows: DiffRows?
        private var collapsed = Set<String>()
        private var lastReveal = -1
        private var observers: [NSObjectProtocol] = []
        private var layouts = DiffLineLayouts()
        private var fontSize: CGFloat = CodeTheme.defaultFontSize
        /// How wide code may be before it wraps; 0 until the pane has a real width.
        private var wrapWidth: CGFloat = 0
        private var prefetch: Task<Void, Never>?
        private var preparedBlock: Int?
        private var viewportUpdate: Task<Void, Never>?
        private var treeFollow: Task<Void, Never>?
        private var lastVerticalScroll: ContinuousClock.Instant?
        private var lastTop: CGFloat?
        private var pinnedFile: Int?
        private var chrome: CGFloat = 0
        private var foldable: CGFloat = 0

        /// How far the reader has scrolled from the very top of the diff.
        private var scrolled: CGFloat {
            guard let scroll else { return 0 }
            return scroll.documentVisibleRect.minY + chrome
        }
        /// Height of the header and controls still covering the top of the diff.
        private var cover: CGFloat { chrome - min(max(scrolled, 0), foldable) }

        fileprivate func setChrome(_ chrome: CGFloat, foldable: CGFloat) {
            guard let scroll, chrome != self.chrome || foldable != self.foldable else { return }
            let distance = max(0, scrolled)
            self.chrome = chrome
            self.foldable = foldable
            scroll.automaticallyAdjustsContentInsets = false
            scroll.contentInsets = NSEdgeInsets(top: chrome, left: 0, bottom: 0, right: 0)
            // The scroller starts below the controls; the header covers its top while shown.
            scroll.scrollerInsets = NSEdgeInsets(top: -foldable, left: 0, bottom: 0, right: 0)
            scroll.contentView.scroll(to: NSPoint(x: scroll.documentVisibleRect.minX, y: distance - chrome))
            scroll.reflectScrolledClipView(scroll.contentView)
            updatePinnedHeader()
        }

        fileprivate func attach(_ table: DiffTable, scroll: DiffScrollView) {
            self.table = table
            self.scroll = scroll
            table.copyRows = { [weak self] rows in rows.compactMap { self?.plainText($0) }.joined(separator: "\n") }
            table.commentTarget = { [weak self] selection in self?.commentTarget(selection) }
            table.compose = { [weak self] target in self?.review?.fileComment = target }
            table.askT3 = { [weak self] selection in self?.askQuestion(selection) }
            table.askQuestion = { [weak self] text in self?.review?.askAbout(text) }
            table.findReferences = { [weak self] name in
                guard let self, let item, let client else { return }
                review?.findReferences(name, item: item, client: client)
            }
            scroll.contentView.postsFrameChangedNotifications = true
            scroll.contentView.postsBoundsChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.sizeColumn() }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updatePinnedHeader() }
            })
            observers.append(NotificationCenter.default.addObserver(forName: .commentOnSelectedLines, object: nil, queue: .main) { [weak self, weak table] _ in
                MainActor.assumeIsolated {
                    guard let self, let table, table.window?.attachedSheet == nil,
                          let target = self.commentTarget(table.selectedRowIndexes) else { NSSound.beep(); return }
                    self.review?.fileComment = target
                }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSScrollView.didLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.followViewport() }
            })
        }

        func detach() {
            prefetch?.cancel()
            viewportUpdate?.cancel()
            viewportUpdate = nil
            treeFollow?.cancel()
            treeFollow = nil
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
        }

        func update(_ next: ReviewSnapshot, review: ReviewSession, collapsed: Set<String>, reveal: Int, fontSize: CGFloat) {
            guard let table, let scroll else { return }
            self.review = review
            let replaced = snapshot !== next
            let resizedText = self.fontSize != fontSize
            if replaced || self.collapsed != collapsed || resizedText {
                let previousRow = table.rows(in: scroll.documentVisibleRect).location
                let previous = rows?.location(previousRow)
                let anchor = previous.flatMap { snapshot?.files[$0.file].filename }
                prefetch?.cancel()
                preparedBlock = nil
                self.fontSize = fontSize
                if replaced || resizedText { layouts = DiffLineLayouts(fontSize: fontSize) }
                snapshot = next
                self.collapsed = collapsed
                rows = DiffRows(next, collapsed: collapsed)
                pinnedFile = nil
                sizeColumn(reloading: true)
                table.reloadData()
                if !replaced, let anchor, let index = next.indices[anchor], let rows {
                    let line = collapsed.contains(anchor) ? -1 : (previous?.line ?? -1)
                    scrollTo(rows.starts[index] + line + 1)
                }
                updatePinnedHeader()
            }
            if replaced || lastReveal != reveal {
                viewportUpdate?.cancel()
                viewportUpdate = nil
                treeFollow?.cancel()
                treeFollow = nil
                lastReveal = reveal
                if let path = review.path, let index = next.indices[path], let rows { scrollTo(rows.starts[index]) }
                lastTop = scroll.documentVisibleRect.minY
            }
        }

        private func scrollTo(_ row: Int) {
            guard let scroll, let table, row >= 0, row < table.numberOfRows else { return }
            // The first file opens at the very top with the PR header; any other row lands just
            // below the controls, once the header has scrolled away.
            let target = row == 0 ? -chrome : table.rect(ofRow: row).minY - (chrome - foldable)
            let y = max(-chrome, min(target, table.bounds.height - scroll.contentSize.height))
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }

        private var lastSliceX: CGFloat = 0
        func tableViewSelectionDidChange(_ notification: Notification) { table?.refreshSelectionEnd() }

        private func followViewport() {
            table?.refreshHover()
            guard let scroll, let review else { return }
            if scroll.documentVisibleRect.minX != lastSliceX {
                lastSliceX = scroll.documentVisibleRect.minX
                refreshHeaderSlices()
            }
            let top = scroll.documentVisibleRect.minY
            guard top != lastTop else { return }
            lastTop = top
            lastVerticalScroll = .now
            guard viewportUpdate == nil, visiblePath != review.path else { return }
            // Publish the highlighted file independently of moving the sidebar viewport.
            viewportUpdate = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                guard let self else { return }
                viewportUpdate = nil
                if let path = visiblePath, path != review.path {
                    review.path = path
                    scheduleTreeFollow()
                }
            }
        }

        private func scheduleTreeFollow() {
            guard treeFollow == nil else { return }
            treeFollow = Task { @MainActor [weak self] in
                while let last = self?.lastVerticalScroll {
                    let deadline = last.advanced(by: .milliseconds(140))
                    if ContinuousClock.now >= deadline { break }
                    do { try await ContinuousClock().sleep(until: deadline) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                treeFollow = nil
                review?.treeFollowRequest += 1
            }
        }

        private var visiblePath: String? {
            guard let scroll, let table, let snapshot else { return nil }
            let y = max(0, scroll.documentVisibleRect.minY + cover)
            guard let here = rows?.location(table.row(at: NSPoint(x: 1, y: y))) else { return nil }
            return snapshot.files[here.file].filename
        }

        private var visibleSlice: (x: CGFloat, width: CGFloat) {
            guard let scroll else { return (0, 0) }
            let rect = scroll.documentVisibleRect
            return (rect.minX, rect.width)
        }

        /// Keep a single header above the native table. AppKit's floating group rows
        /// detach and reattach controls as the diff crosses each file boundary.
        private func updatePinnedHeader() {
            guard let table, let scroll, let rows else { return }
            let rect = scroll.documentVisibleRect
            // The PR header scrolls away with the diff; publishing how far is render-only.
            let header = min(max(rect.minY + chrome, 0), foldable)
            if abs((review?.headerScroll ?? 0) - header) >= 0.5 || (header == 0) != ((review?.headerScroll ?? 0) == 0) {
                review?.headerScroll = header
            }
            let cover = chrome - header
            scroll.pinnedTop = cover
            let top = rect.minY + cover
            guard let location = rows.location(table.row(at: NSPoint(x: max(1, rect.minX + 1), y: max(0, top)))),
                  top > table.rect(ofRow: rows.starts[location.file]).minY else {
                scroll.setPinnedHeader(offset: nil)
                return
            }
            if location.file != pinnedFile {
                pinnedFile = location.file
                configureHeader(scroll.pinnedHeader, file: location.file)
            }
            let next = location.file + 1
            let offset = rows.starts.indices.contains(next)
                ? min(0, table.rect(ofRow: rows.starts[next]).minY - top - table.rowHeight) : 0
            scroll.setPinnedHeader(offset: offset)
        }

        /// File headers right-align their actions inside the viewport, so they follow its
        /// width and horizontal offset. Only the few header views on screen are touched.
        private func refreshHeaderSlices() {
            guard let table, let scroll, let rows else { return }
            let slice = visibleSlice
            let visible = table.rows(in: scroll.documentVisibleRect)
            guard visible.length > 0, let first = rows.location(visible.location),
                  let last = rows.location(NSMaxRange(visible) - 1) else { return }
            for file in first.file...last.file {
                (table.view(atColumn: 0, row: rows.starts[file], makeIfNecessary: false) as? DiffHeader)?.visibleSlice = slice
            }
        }

        /// The column always matches the pane; code wider than that wraps. When the width
        /// changes, only rows whose code might wrap at the old or new width are re-measured.
        private func sizeColumn(reloading: Bool = false) {
            guard let table, let column = table.tableColumns.first, let scroll, let snapshot else { return }
            let width = scroll.contentSize.width
            if abs(column.width - width) > 0.5 { column.width = width }
            // Before the first layout the pane has no real width; wrapping to it would be wasted work.
            let wrap = width < 120 ? 0 : CodeTheme.wrapWidth(rowWidth: width, digits: snapshot.lineDigits, fontSize: fontSize)
            let previous = wrapWidth
            wrapWidth = wrap
            if !reloading && previous != wrap { noteWrappedHeights(from: previous, to: wrap) }
            refreshHeaderSlices()
            updatePinnedHeader()
        }

        private func noteWrappedHeights(from old: CGFloat, to new: CGFloat) {
            guard let table, let snapshot, let rows, rows.count == table.numberOfRows else { return }
            // A line can change height only if it may be wider than the narrower of the two widths.
            let narrower = old == 0 || new == 0 ? max(old, new) : min(old, new)
            let limit = narrower / CodeTheme.advance(for: fontSize)
            var changed = IndexSet()
            for (file, start) in rows.starts.enumerated() where !collapsed.contains(snapshot.files[file].filename) {
                for (line, bound) in snapshot.columns[file].enumerated() where CGFloat(bound) > limit {
                    changed.insert(start + 1 + line)
                }
            }
            guard !changed.isEmpty else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                table.noteHeightOfRows(withIndexesChanged: changed)
            }
            // Rows already on screen redraw their code at the new width.
            let visible = table.rows(in: table.visibleRect)
            for row in visible.location..<NSMaxRange(visible) where changed.contains(row) {
                table.rowView(atRow: row, makeIfNecessary: false)?.needsDisplay = true
            }
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard let snapshot, let rows, let loc = rows.location(row) else { return CodeTheme.fileHeaderHeight }
            if rows.isGap(row) { return CodeTheme.fileGapHeight }
            // File headers, and the row of a file whose patch GitHub left out: an asset
            // preview card, or the recovery row for text.
            guard snapshot.lines[loc.file].indices.contains(loc.line) else {
                if loc.line >= 0, let asset = snapshot.files[loc.file].asset { return asset.rowHeight }
                return CodeTheme.fileHeaderHeight
            }
            if snapshot.lines[loc.file][loc.line].kind == .hunk { return CodeTheme.separatorHeight(fontSize: fontSize) }
            let lines = wrapWidth > 0 ? layouts.lineCount(file: loc.file, line: loc.line, snapshot: snapshot, width: wrapWidth) : 1
            return CodeTheme.diffRowHeight(lines: lines, fontSize: fontSize)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows?.count ?? 0 }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            guard let rows, let location = rows.location(row) else { return false }
            return location.line >= 0 && !rows.isGap(row)
        }
        private func prepareNearbyRows(_ row: Int, snapshot: ReviewSnapshot) {
            let block = row / 64
            guard block != preparedBlock, let rows else { return }
            let forward = block >= (preparedBlock ?? block)
            preparedBlock = block
            prefetch?.cancel()
            let start = max(0, (block - (forward ? 0 : 2)) * 64)
            let end = min(rows.count, (block + (forward ? 3 : 1)) * 64)
            prefetch = Task.detached(priority: .utility) { [layouts] in
                for next in start..<end {
                    if Task.isCancelled { return }
                    guard let loc = rows.location(next), snapshot.lines[loc.file].indices.contains(loc.line) else { continue }
                    _ = layouts.layout(file: loc.file, line: loc.line, snapshot: snapshot)
                }
            }
        }

        /// The selected lines of one file, quoted for an Ask T3 question.
        private func askQuestion(_ selection: IndexSet) -> String? {
            guard UserDefaults.standard.bool(forKey: "t3MCPEnabled"), T3MCP.executable != nil,
                  let snapshot, let rows, let first = selection.first,
                  let start = rows.location(first) else { return nil }
            let lines = snapshot.lines[start.file]
            var picked: [PatchLine] = []
            for row in selection {
                guard let spot = rows.location(row), spot.file == start.file, lines.indices.contains(spot.line) else { continue }
                let line = lines[spot.line]
                if line.kind == .addition || line.kind == .deletion || line.kind == .context { picked.append(line) }
            }
            guard !picked.isEmpty else { return nil }
            let path = snapshot.files[start.file].filename
            var place = "selected lines"
            if let range = PatchLine.commentRange(picked[...]) {
                let side = range.side == .left ? "old" : "new"
                let low = range.lines.lowerBound, high = range.lines.upperBound
                place = low == high ? "\(side) line \(low)" : "\(side) lines \(low)–\(high)"
            }
            var code: [String] = []
            for line in picked {
                let mark: String = line.kind == .addition ? "+" : (line.kind == .deletion ? "-" : " ")
                code.append(mark + line.text)
            }
            return "About \(path), \(place):\n\n```diff\n" + code.joined(separator: "\n") + "\n```\n\n"
        }

        private func commentTarget(_ selection: IndexSet) -> FileCommentTarget? {
            guard let item, let snapshot, let first = selection.first, let last = selection.last,
                  last - first + 1 == selection.count,
                  let start = rows?.location(first), let end = rows?.location(last),
                  start.file == end.file, start.line >= 0,
                  snapshot.lines[start.file].indices.contains(end.line),
                  let range = PatchLine.commentRange(snapshot.lines[start.file][start.line...end.line]) else { return nil }
            return review?.commentTarget(path: snapshot.files[start.file].filename, range: range, item: item)
        }

        func updateHeaders(version: Int) {
            guard version != viewedVersion, let table, let scroll, let snapshot, let rows else { return }
            viewedVersion = version
            if let pinnedFile { configureActions(scroll.pinnedHeader, path: snapshot.files[pinnedFile].filename) }
            let visible = table.rows(in: scroll.documentVisibleRect)
            guard visible.length > 0, let first = rows.location(visible.location),
                  let last = rows.location(NSMaxRange(visible) - 1) else { return }
            for index in first.file...last.file {
                if let header = table.view(atColumn: 0, row: rows.starts[index], makeIfNecessary: false) as? DiffHeader {
                    configureActions(header, path: snapshot.files[index].filename)
                }
            }
        }

        private func configureActions(_ header: DiffHeader, path: String) {
            guard let item, let client, let review, let viewed else { return }
            header.viewedButton.state = viewed.files[path] == true ? .on : .off
            header.viewedButton.isEnabled = viewed.files[path] != nil && !viewed.pending.contains(path)
            header.markViewed = { viewed.toggle(path, item: item, client: client) }
            let target = review.commentTarget(path: path, range: nil, item: item)
            header.commentButton.isEnabled = target != nil
            header.comment = { review.fileComment = target }
        }

        private func configureHeader(_ header: DiffHeader, file index: Int) {
            guard let snapshot, let review else { return }
            let file = snapshot.files[index]
            header.configure(path: file.filename, status: file.status, collapsed: collapsed.contains(file.filename),
                             additions: file.additions, deletions: file.deletions)
            header.fold = {
                if !review.collapsedFiles.insert(file.filename).inserted { review.collapsedFiles.remove(file.filename) }
            }
            header.openFile = { review.reveal(file.filename); review.mode = .source; review.singleFile = true }
            configureActions(header, path: file.filename)
        }

        private func plainText(_ row: Int) -> String? {
            guard let snapshot, let loc = rows?.location(row) else { return nil }
            if loc.line < 0 { return snapshot.files[loc.file].filename }
            let lines = snapshot.lines[loc.file]
            return lines.indices.contains(loc.line) ? lines[loc.line].text : nil
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            guard let snapshot, let rows, let loc = rows.location(row) else { return nil }
            if rows.isGap(row) {
                let id = NSUserInterfaceItemIdentifier("diffGapRow")
                let view = tableView.makeView(withIdentifier: id, owner: self) as? DiffGapRow ?? DiffGapRow()
                view.identifier = id
                return view
            }
            guard snapshot.lines[loc.file].indices.contains(loc.line) else {
                let id = NSUserInterfaceItemIdentifier("diffHeaderRow")
                let view = tableView.makeView(withIdentifier: id, owner: self) as? DiffHeaderRow ?? DiffHeaderRow()
                view.identifier = id
                return view
            }
            let id = NSUserInterfaceItemIdentifier("diffTextRow")
            let view = tableView.makeView(withIdentifier: id, owner: self) as? DiffTextRow ?? DiffTextRow()
            view.identifier = id
            prepareNearbyRows(row, snapshot: snapshot)
            let line = snapshot.lines[loc.file][loc.line]
            view.display(layouts.layout(file: loc.file, line: loc.line, snapshot: snapshot), text: line.spokenLabel,
                         kind: line.kind, fill: line.fill, digits: snapshot.lineDigits, fontSize: fontSize)
            view.toolTip = line.coordinates
            // A gutter comment button appears on hover (and on a selected line) for lines that
            // can take a review comment; it comments on the selection when this row is in it.
            let commentable = line.kind == .addition || line.kind == .deletion || line.kind == .context
            view.setAccessibilityCustomActions(commentable ? [NSAccessibilityCustomAction(name: "Comment on line") { [weak view] in
                view?.comment?()
                return true
            }] : [])
            view.comment = commentable ? { [weak self, weak tableView] in
                guard let self, let tableView else { return }
                let selection = tableView.selectedRowIndexes.contains(row) ? tableView.selectedRowIndexes : IndexSet(integer: row)
                if !tableView.selectedRowIndexes.contains(row) { tableView.selectRowIndexes(selection, byExtendingSelection: false) }
                if let target = self.commentTarget(selection) { self.review?.fileComment = target }
            } : nil
            return view
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let snapshot, let review, let rows, let loc = rows.location(row), !rows.isGap(row) else { return nil }
            let file = snapshot.files[loc.file]
            if loc.line < 0 {
                let id = NSUserInterfaceItemIdentifier("fileHeader")
                let header = tableView.makeView(withIdentifier: id, owner: self) as? DiffHeader ?? DiffHeader()
                header.identifier = id
                configureHeader(header, file: loc.file)
                header.visibleSlice = visibleSlice
                return header
            }
            if snapshot.lines[loc.file].isEmpty, let item, let client, let asset = file.asset {
                return NSHostingView(rootView: AssetPreview(file: file, kind: asset, item: item, review: review, client: client)
                    .padding(.leading, CodeTheme.codeStart(snapshot.lineDigits, fontSize: fontSize))
                    .padding(.vertical, 10).padding(.trailing, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
            }
            if snapshot.lines[loc.file].isEmpty, let item, let client {
                return NSHostingView(rootView: PatchRecoveryRow(file: file, item: item, review: review, client: client)
                    .padding(.leading, 10).frame(maxWidth: .infinity, alignment: .leading))
            }
            return nil
        }
    }
}

private final class DiffScrollView: NSScrollView {
    let pinnedHeader = DiffHeader()
    private let headerClip = HeaderClip()
    private var offset: CGFloat?
    /// Where the visible diff starts below the header and controls drawn over it.
    var pinnedTop: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        headerClip.clipsToBounds = true
        headerClip.isHidden = true
        headerClip.addSubview(pinnedHeader)
        addSubview(headerClip, positioned: .above, relativeTo: contentView)
    }

    required init?(coder: NSCoder) { nil }

    func setPinnedHeader(offset: CGFloat?) {
        if self.offset != offset {
            self.offset = offset
            headerClip.isHidden = offset == nil
        }
        positionHeader()
    }

    override func layout() {
        super.layout()
        positionHeader()
    }

    private func positionHeader() {
        guard let offset, let table = documentView as? NSTableView else { return }
        let clip = contentView.frame
        let height = table.rowHeight
        let frame = NSRect(x: clip.minX, y: isFlipped ? clip.minY + pinnedTop : clip.maxY - pinnedTop - height,
                           width: clip.width, height: height)
        if headerClip.frame != frame { headerClip.frame = frame }
        let headerFrame = NSRect(x: 0, y: offset, width: clip.width, height: height)
        if pinnedHeader.frame != headerFrame { pinnedHeader.frame = headerFrame }
    }
}

private final class HeaderClip: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

final class DiffTable: NSTableView {
    /// The one row whose gutter shows the comment button under the mouse.
    private(set) var hoveredRow = -1 { didSet { if hoveredRow != oldValue { redrawBubble(oldValue); redrawBubble(hoveredRow) } } }
    /// The last row of a selection keeps its button, so the selection can be commented on.
    private(set) var selectionEnd = -1 { didSet { if selectionEnd != oldValue { redrawBubble(oldValue); redrawBubble(selectionEnd) } } }
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hoveredRow = row(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredRow = -1
    }
    /// Content moves under a still pointer while scrolling, so hover follows the pointer.
    func refreshHover() {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        hoveredRow = visibleRect.contains(point) ? row(at: point) : -1
    }
    func refreshSelectionEnd() {
        let rows = selectedRowIndexes
        selectionEnd = rows.count > 1 ? (rows.last ?? -1) : -1
    }
    private func redrawBubble(_ row: Int) {
        guard row >= 0, row < numberOfRows, let view = rowView(atRow: row, makeIfNecessary: false) as? DiffTextRow else { return }
        view.setNeedsDisplay(view.bubble)
    }

    var commentTarget: ((IndexSet) -> FileCommentTarget?)?
    var compose: ((FileCommentTarget) -> Void)?
    /// Opens the references panel for a name, like clicking a symbol on GitHub.
    var findReferences: ((String) -> Void)?
    private var menuName: String?

    /// The name under a point in the table, if the point is on code.
    func name(at point: NSPoint) -> String? {
        let row = row(at: point)
        guard row >= 0, let view = rowView(atRow: row, makeIfNecessary: false) as? DiffTextRow else { return nil }
        return view.name(at: view.convert(point, from: self))
    }

    /// ⌘-click on a name shows where it is defined and used.
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let name = name(at: convert(event.locationInWindow, from: nil)) {
            findReferences?(name)
            return
        }
        super.mouseDown(with: event)
    }
    /// Returns the question text for the selected lines when T3 is set up, nil otherwise.
    var askT3: ((IndexSet) -> String?)?
    private var selectedQuestion: String?
    private var selectedTarget: FileCommentTarget?
    override func menu(for event: NSEvent) -> NSMenu? {
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        guard clicked >= 0 else { return nil }
        if !selectedRowIndexes.contains(clicked) { selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menuName = name(at: convert(event.locationInWindow, from: nil))
        if let menuName {
            let find = menu.addItem(withTitle: "Find References to “\(menuName)”", action: #selector(findMenuName), keyEquivalent: "")
            find.target = self
            menu.addItem(.separator())
        }
        let entry = menu.addItem(withTitle: "Comment on selected lines…", action: #selector(commentSelection), keyEquivalent: "c")
        entry.keyEquivalentModifierMask = [.command, .option]
        entry.target = self
        selectedTarget = commentTarget?(selectedRowIndexes)
        entry.isEnabled = selectedTarget != nil
        selectedQuestion = askT3?(selectedRowIndexes)
        if selectedQuestion != nil {
            let ask = menu.addItem(withTitle: "Ask T3 about selected lines…", action: #selector(askSelection), keyEquivalent: "")
            ask.target = self
        }
        let copy = menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        copy.target = self
        return menu
    }

    @objc private func findMenuName() {
        if let menuName { findReferences?(menuName) }
    }

    @objc private func askSelection() {
        if let selectedQuestion { askQuestion?(selectedQuestion) }
    }
    var askQuestion: ((String) -> Void)?

    @objc private func commentSelection() {
        if let selectedTarget { compose?(selectedTarget) }
    }
    var copyRows: ((IndexSet) -> String)?
    @objc func copy(_ sender: Any?) {
        guard let text = copyRows?(selectedRowIndexes), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// Draw directly into AppKit's virtualized row. A text field or a second backing
/// layer for every code line adds layout and compositing work during fast scrolling.
private final class DiffTextRow: NSTableRowView {
    /// Rows are laid out by hand, never with constraints. Without this, every row the table
    /// adds while scrolling asks the whole SwiftUI window to re-measure itself.
    override var needsUpdateConstraints: Bool { get { false } set {} }
    var comment: (() -> Void)?
    /// The gutter comment button, drawn over the +/− marker column so the line number stays legible.
    var bubble: NSRect {
        NSRect(x: CodeTheme.inset + CGFloat(digits) * CodeTheme.advance(for: fontSize) + 3,
               y: ((CodeTheme.lineHeight(for: fontSize) - 16) / 2).rounded(), width: 16, height: 16)
    }
    private var digits = CodeTheme.numberColumns
    private var fontSize = CodeTheme.defaultFontSize

    override func mouseDown(with event: NSEvent) {
        if comment != nil, showsBubble, bubble.insetBy(dx: -3, dy: -4).contains(convert(event.locationInWindow, from: nil)) {
            comment?()
            return
        }
        super.mouseDown(with: event)
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        comment = nil
    }

    /// The table owns hover and selection state, so only one row can show the button at a
    /// time; per-row tracking areas missed exits while scrolling and left buttons behind.
    private var showsBubble: Bool {
        guard let table = superview as? DiffTable else { return false }
        let row = table.row(for: self)
        return row >= 0 && (row == table.hoveredRow || row == table.selectionEnd)
    }

    private var line: DiffLineLayout?
    /// The code split at the row's current width, kept until the width or line changes.
    private var wrapped: (width: CGFloat, lines: [CTLine])?
    private var fill: NSColor?
    private var kind = PatchLine.Kind.context
    func display(_ line: DiffLineLayout, text: String, kind: PatchLine.Kind, fill: NSColor?, digits: Int,
                 fontSize: CGFloat = CodeTheme.defaultFontSize) {
        if self.line !== line { wrapped = nil }
        self.line = line
        self.digits = digits
        self.fontSize = fontSize
        self.kind = kind
        self.fill = fill
        setAccessibilityLabel(text)
        needsDisplay = true
    }

    override func drawBackground(in dirtyRect: NSRect) {
        // Separators draw their own rounded bar instead of a full-width band.
        if let fill, kind != .hunk {
            fill.setFill()
            dirtyRect.intersection(visibleRect).fill()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext, let line else { return }
        let step = CodeTheme.lineHeight(for: fontSize)
        let start = CodeTheme.codeStart(digits, fontSize: fontSize)
        if kind == .hunk {
            drawSeparator(line, start: start, context: context)
            return
        }
        // The edge bar is solid for additions and dashed for deletions, so the change type
        // reads without color too (there is no +/− column).
        if kind == .addition {
            CodeTheme.additionEdge.setFill()
            NSRect(x: 0, y: 0, width: CodeTheme.edge, height: bounds.height).intersection(dirtyRect).fill()
        } else if kind == .deletion {
            CodeTheme.deletionEdge.setFill()
            var y: CGFloat = 0
            while y < bounds.height {
                NSRect(x: 0, y: y, width: CodeTheme.edge, height: 2).intersection(dirtyRect).fill()
                y += 4
            }
        }
        let width = CodeTheme.wrapWidth(rowWidth: bounds.width, digits: digits, fontSize: fontSize)
        if wrapped?.width != width { wrapped = (width, line.lines(width: width)) }
        let pieces = wrapped?.lines ?? [line.body]
        if !line.emphasis.isEmpty, kind == .addition || kind == .deletion {
            drawChangedWords(line.emphasis, pieces: pieces, start: start, step: step)
        }
        context.saveGState()
        context.textMatrix = .identity
        if isFlipped {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        // The first line sits at the top; wrapped lines follow one line height apart.
        let font = CodeTheme.font(size: fontSize)
        let firstBaseline = bounds.height - step + ((step - (font.ascender - font.descender)) / 2 - font.descender).rounded()
        context.textPosition = CGPoint(x: CodeTheme.inset, y: firstBaseline)
        CTLineDraw(line.gutter, context)
        for (index, piece) in pieces.enumerated() {
            context.textPosition = CGPoint(x: start, y: firstBaseline - CGFloat(index) * step)
            CTLineDraw(piece, context)
        }
        context.restoreGState()
        if comment != nil && showsBubble { drawCommentButton() }
    }

    /// The name under a point in this row's code, using the lines as last drawn.
    func name(at point: NSPoint) -> String? {
        guard let line, kind != .hunk else { return nil }
        let step = CodeTheme.lineHeight(for: fontSize)
        let pieces = wrapped?.lines ?? [line.body]
        let fromTop = isFlipped ? point.y : bounds.height - point.y
        let index = Int(fromTop / step)
        let x = point.x - CodeTheme.codeStart(digits, fontSize: fontSize)
        guard pieces.indices.contains(index), x >= 0,
              x <= CGFloat(CTLineGetTypographicBounds(pieces[index], nil, nil, nil)) else { return nil }
        return line.identifier(around: CTLineGetStringIndexForPosition(pieces[index], CGPoint(x: x, y: 0)))
    }

    /// Tints the words that changed against the paired line, on whichever screen line they wrap to.
    private func drawChangedWords(_ ranges: [NSRange], pieces: [CTLine], start: CGFloat, step: CGFloat) {
        (kind == .addition ? CodeTheme.additionWord : CodeTheme.deletionWord).setFill()
        for (index, piece) in pieces.enumerated() {
            let span = CTLineGetStringRange(piece)
            let top = isFlipped ? CGFloat(index) * step : bounds.height - CGFloat(index + 1) * step
            for range in ranges {
                let low = max(range.location, span.location), high = min(NSMaxRange(range), span.location + span.length)
                guard high > low else { continue }
                let x1 = CTLineGetOffsetForStringIndex(piece, low, nil), x2 = CTLineGetOffsetForStringIndex(piece, high, nil)
                let box = NSRect(x: start + x1 - 1, y: top + 2, width: x2 - x1 + 2, height: step - 4)
                NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
            }
        }
    }

    /// A quiet rounded bar standing for the unchanged lines between hunks, like T3 Code's
    /// "N unmodified lines" rows. A label wider than the pane is shortened with an ellipsis.
    private func drawSeparator(_ line: DiffLineLayout, start: CGFloat, context: CGContext) {
        let bar = NSRect(x: 6, y: 2, width: max(0, bounds.width - 14), height: bounds.height - 4)
        CodeTheme.separatorFill.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 5, yRadius: 5).fill()
        let available = bar.maxX - 10 - start
        var label = line.body
        if line.bodyWidth > available, available > 0 {
            let font = NSFont.systemFont(ofSize: max(10.5, fontSize - 1))
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [
                .font: font, .foregroundColor: CodeTheme.separatorText]))
            label = CTLineCreateTruncatedLine(line.body, Double(available), .end, ellipsis) ?? line.body
        }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(label, &ascent, &descent, nil)
        context.saveGState()
        context.textMatrix = .identity
        if isFlipped {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.textPosition = CGPoint(x: start, y: ((bounds.height - ascent - descent) / 2 + descent).rounded())
        CTLineDraw(label, context)
        context.restoreGState()
    }

    private func drawCommentButton() {
        // A quiet tinted chip rather than a solid blue block, so it reads as a hint.
        let rect = bubble
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        NSColor(Ink.blue).withAlphaComponent(0.2).setFill()
        shape.fill()
        NSColor(Ink.blue).withAlphaComponent(0.5).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        let symbol = NSImage(systemSymbolName: "plus", accessibilityDescription: "Comment on line")?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))
        guard let symbol else { return }
        let tinted = NSImage(size: symbol.size, flipped: false) { box in
            symbol.draw(in: box)
            NSColor(Ink.blue).set()
            box.fill(using: .sourceAtop)
            return true
        }
        tinted.draw(in: NSRect(x: (rect.midX - symbol.size.width / 2).rounded(), y: (rect.midY - symbol.size.height / 2).rounded(),
                               width: symbol.size.width, height: symbol.size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// The row that holds a sticky file header.
private final class DiffHeaderRow: NSTableRowView {
    /// Rows are laid out by hand, never with constraints. Without this, every row the table
    /// adds while scrolling asks the whole SwiftUI window to re-measure itself.
    override var needsUpdateConstraints: Bool { get { false } set {} }
}

/// Plain space separating one expanded file block from the next, as in T3 Code.
private final class DiffGapRow: NSTableRowView {
    /// Rows are laid out by hand, never with constraints. Without this, every row the table
    /// adds while scrolling asks the whole SwiftUI window to re-measure itself.
    override var needsUpdateConstraints: Bool { get { false } set {} }
    override func draw(_ dirtyRect: NSRect) {
        CodeTheme.background.setFill()
        dirtyRect.fill()
    }
}

/// The sticky header that starts each file: fold control, path, line counts and actions.
private final class DiffHeader: NSView {
    /// Rows are laid out by hand, never with constraints. Without this, every row the table
    /// adds while scrolling asks the whole SwiftUI window to re-measure itself.
    override var needsUpdateConstraints: Bool { get { false } set {} }
    let toggle = NSButton()
    let fileButton = ChipButton(title: "View file", symbol: "doc.text.magnifyingglass", quiet: true,
                                accessibilityName: "View full file")
    let viewedButton = ChipButton(title: "Viewed", symbol: "circle", toggles: true)
    // A different glyph from the PR-level Comment in the toolbar, since this one targets the file.
    let commentButton = ChipButton(title: "Comment", symbol: "plus.bubble", quiet: true,
                                   accessibilityName: "Comment on file")
    var markViewed: (() -> Void)?
    var comment: (() -> Void)?
    let stats = NSTextField(labelWithString: "")
    private let actionDivider = NSView()

    var fold: (() -> Void)?
    var openFile: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        toggle.isBordered = false
        toggle.imagePosition = .imageLeading
        toggle.imageHugsTitle = true
        // Folders truncate from the left so the file name itself stays visible.
        (toggle.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingHead
        toggle.font = .systemFont(ofSize: 12, weight: .regular)
        toggle.contentTintColor = NSColor(Ink.dim)
        toggle.target = self
        toggle.action = #selector(toggleFile)
        fileButton.target = self
        fileButton.action = #selector(showFile)
        fileButton.toolTip = "Open full file"
        stats.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        viewedButton.target = self
        viewedButton.action = #selector(toggleViewed)
        viewedButton.toolTip = "Mark this file as viewed on GitHub"
        commentButton.target = self
        commentButton.action = #selector(commentOnFile)
        commentButton.toolTip = "Comment on this file. For a line comment, select diff rows and Control-click."
        actionDivider.wantsLayer = true
        actionDivider.layer?.backgroundColor = NSColor(white: 1, alpha: 0.1).cgColor
        for view in [toggle, stats, fileButton, commentButton, actionDivider, viewedButton] { addSubview(view) }
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        // Like T3 Code, the header shares the black code surface; one hairline below it keeps
        // the sticky header apart from the code scrolling underneath.
        CodeTheme.background.setFill()
        bounds.fill()
        let scale = window?.backingScaleFactor ?? 2
        CodeTheme.headerRule.setFill()
        NSRect(x: 0, y: isFlipped ? bounds.maxY - 1 / scale : 0, width: bounds.width, height: 1 / scale).fill()
    }

    /// The part of the header the reader can see. The diff column can be much wider than
    /// the viewport (long code lines), so actions are kept inside the visible slice.
    var visibleSlice: (x: CGFloat, width: CGFloat) = (0, 0) { didSet { if oldValue != visibleSlice { needsLayout = true } } }

    override func layout() {
        super.layout()
        let start = visibleSlice.width > 0 ? visibleSlice.x : 0
        let width = visibleSlice.width > 0 ? min(visibleSlice.width, bounds.width - start) : bounds.width
        let mid = { (h: CGFloat) in ((self.bounds.height - h) / 2).rounded() }
        // Viewed stays anchored at the trailing edge so reviewers can check files down a
        // straight vertical line; lower-frequency actions sit grouped quietly beside it.
        // Labels when the pane has room (they read faster than icons); icons with labeled
        // tooltips and accessibility names when it is narrow.
        commentButton.compact = width < 720
        fileButton.compact = width < 640
        viewedButton.compact = width < 360
        var right = start + width - 10
        let viewedSize = viewedButton.intrinsicContentSize
        right -= viewedSize.width
        viewedButton.frame = NSRect(x: right, y: mid(viewedSize.height), width: viewedSize.width, height: viewedSize.height)
        right -= 7
        actionDivider.frame = NSRect(x: right, y: mid(12), width: 1, height: 12)
        right -= 6
        for chip in [commentButton, fileButton] {
            let size = chip.intrinsicContentSize
            right -= size.width
            chip.frame = NSRect(x: right, y: mid(size.height), width: size.width, height: size.height)
            right -= 2
        }
        // The line counts sit with the actions on the right, as in T3 Code.
        right -= 8
        let statsWidth = ceil(stats.attributedStringValue.size().width) + 4
        let statsHeight = stats.intrinsicContentSize.height
        right -= statsWidth
        stats.frame = NSRect(x: right, y: mid(statsHeight), width: statsWidth, height: statsHeight)
        let available = max(0, right - 10 - (start + 8))
        // The collapse target spans the full row height.
        toggle.frame = NSRect(x: start + 8, y: 0,
                              width: min(available, toggle.intrinsicContentSize.width), height: bounds.height)
    }

    func configure(path: String, status: String, collapsed: Bool, additions: Int, deletions: Int) {
        needsLayout = true
        let slash = path.lastIndex(of: "/").map { path.index(after: $0) } ?? path.startIndex
        let title = NSMutableAttributedString(string: " " + path[..<slash], attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor(Ink.dim)])
        title.append(NSAttributedString(string: String(path[slash...]), attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor(Ink.text)]))
        toggle.attributedTitle = title
        toggle.setAccessibilityLabel(path)
        toggle.setAccessibilityValue(collapsed ? "Collapsed" : "Expanded")
        let symbol = NSImage(systemSymbolName: collapsed ? "chevron.right" : "chevron.down",
                             accessibilityDescription: collapsed ? "Expand" : "Collapse")
        toggle.image = symbol?.withSymbolConfiguration(.init(pointSize: 9, weight: .bold))
        toggle.toolTip = (collapsed ? "Expand " : "Collapse ") + path
        toggle.setAccessibilityHelp(status.capitalized)
        let counts = NSMutableAttributedString(string: "+\(additions)", attributes: [.foregroundColor: CodeTheme.additionNumber])
        counts.append(NSAttributedString(string: " −\(deletions)", attributes: [.foregroundColor: CodeTheme.deletionNumber]))
        counts.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
                            range: NSRange(location: 0, length: counts.length))
        stats.attributedStringValue = counts
    }
    @objc private func toggleFile() { fold?() }
    @objc private func toggleViewed() { markViewed?() }
    @objc private func commentOnFile() { comment?() }
    @objc private func showFile() { openFile?() }
}

/// A small rounded AppKit button that matches the SwiftUI controls. It draws itself (no extra
/// layers) because it lives in floating table rows that are redrawn while scrolling.
final class ChipButton: NSButton {
    private let symbol: String
    private let toggles: Bool
    /// Quiet chips have no fill or border at rest, so a row repeated for every file
    /// does not compete with the code. They keep the same hit area.
    private let quiet: Bool
    /// Icon only; the title moves to the tooltip and accessibility label.
    var compact = false {
        didSet { if compact != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } }
    }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(title: String, symbol: String, toggles: Bool = false, quiet: Bool = false, accessibilityName: String? = nil) {
        self.symbol = symbol
        self.toggles = toggles
        self.quiet = quiet
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(toggles ? .pushOnPushOff : .momentaryChange)
        setAccessibilityRole(toggles ? .checkBox : .button)
        setAccessibilityLabel(accessibilityName ?? title)
    }
    required init?(coder: NSCoder) { nil }

    override var state: NSControl.StateValue { didSet { needsDisplay = true } }
    override var isEnabled: Bool { didSet { needsDisplay = true } }
    private var on: Bool { toggles && state == .on }

    private var label: NSAttributedString {
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                                                       .foregroundColor: tint])
    }
    private var tint: NSColor {
        if on { return NSColor(Ink.green) }
        return hovered && isEnabled ? NSColor(Ink.text) : NSColor(Ink.dim)
    }
    private var icon: NSImage? {
        NSImage(systemSymbolName: on ? "checkmark.circle.fill" : symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: compact ? 10.5 : 10, weight: .semibold))
    }

    override var intrinsicContentSize: NSSize {
        // The whole 24-point row height is clickable; the drawn chip is 20 points tall.
        compact ? NSSize(width: 24, height: 24) : NSSize(width: ceil(label.size().width) + 14 + 5 + 16, height: 24)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 2.5), xRadius: Radius.chip, yRadius: Radius.chip)
        let resting = quiet && !hovered && !isHighlighted
        let base: NSColor = on ? NSColor(Ink.green).withAlphaComponent(0.13)
            : NSColor.white.withAlphaComponent(isHighlighted ? 0.12 : (hovered && isEnabled ? 0.085 : (quiet ? 0 : 0.045)))
        base.setFill()
        shape.fill()
        if !resting {
            (on ? NSColor(Ink.green).withAlphaComponent(0.3) : NSColor.white.withAlphaComponent(0.09)).setStroke()
            shape.lineWidth = 1
            shape.stroke()
        }
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        var x: CGFloat = compact ? ((bounds.width - (icon?.size.width ?? 0)) / 2).rounded() : 8
        if let icon {
            let tinted = NSImage(size: icon.size, flipped: false) { rect in
                icon.draw(in: rect)
                self.tint.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let y = ((bounds.height - icon.size.height) / 2).rounded()
            tinted.draw(in: NSRect(x: x, y: y, width: icon.size.width, height: icon.size.height),
                        from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
            x += icon.size.width + 5
        }
        guard !compact else { return }
        let text = label
        let size = text.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(alpha)
        text.draw(at: NSPoint(x: x, y: ((bounds.height - size.height) / 2).rounded()))
        NSGraphicsContext.restoreGraphicsState()
    }
}
