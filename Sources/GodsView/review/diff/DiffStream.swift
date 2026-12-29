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
    private let projected: [[DiffDisplayLine]]?

    init(_ snapshot: ReviewSnapshot, collapsed: Set<String>, options: DiffPresentation = DiffPresentation()) {
        let projection = options.split || !options.showsWhitespace
            ? snapshot.lines.map { DiffDisplayLine.make($0, options: options) }
            : nil
        projected = projection
        var total = 0
        let last = snapshot.files.count - 1
        starts = snapshot.files.indices.map { index in
            let start = total
            total += 1
            // Collapsed headers stack directly; their divider separates them.
            if !collapsed.contains(snapshot.files[index].filename) {
                total += max(1, projection?[index].count ?? snapshot.lines[index].count)
                if index < last { total += 1 }
            }
            return start
        }
        count = total
    }

    func line(file: Int, offset: Int, snapshot: ReviewSnapshot) -> DiffDisplayLine? {
        if let projected {
            return projected[file].indices.contains(offset) ? projected[file][offset] : nil
        }
        return snapshot.lines[file].indices.contains(offset) ? DiffDisplayLine(offset) : nil
    }

    func lineCount(file: Int, snapshot: ReviewSnapshot) -> Int {
        projected?[file].count ?? snapshot.lines[file].count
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
    var options = DiffPresentation()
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
        scroll.hasHorizontalScroller = !options.wraps && !options.split
        scroll.horizontalScrollElasticity = scroll.hasHorizontalScroller ? .automatic : .none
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
        let hasHorizontalScroller = !options.wraps && !options.split
        if scroll.hasHorizontalScroller != hasHorizontalScroller {
            scroll.hasHorizontalScroller = hasHorizontalScroller
            scroll.horizontalScrollElasticity = hasHorizontalScroller ? .automatic : .none
        }
        context.coordinator.update(snapshot, review: review, collapsed: collapsed, reveal: reveal, fontSize: fontSize, options: options)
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
        private var paneWidth: CGFloat = 0
        private var options = DiffPresentation()
        private var nowrapWidth: CGFloat = 0
        private var prefetch: Task<Void, Never>?
        private var preparedBlock: Int?
        private var viewportUpdate: Task<Void, Never>?
        private var treeFollow: Task<Void, Never>?
        private var lastVerticalScroll: ContinuousClock.Instant?
        private var lastTop: CGFloat?
        private var pinnedFile: Int?
        private var editor: (row: Int, draft: InlineReviewDraft)?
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
            table.copyRows = { [weak self] rows, column in rows.compactMap { self?.patchLine(at: $0, column: column)?.text }.joined(separator: "\n") }
            table.commentTarget = { [weak self] selection, column in self?.commentTarget(selection, column: column) }
            table.compose = { [weak self] selection, column in self?.openEditor(selection, column: column) }
            table.cancelEditor = { [weak self] in
                guard let self, let editor, !editor.draft.posting else { return false }
                closeEditor()
                return true
            }
            table.codeForRow = { [weak self] row, column in self?.patchLine(at: row, column: column)?.code }
            table.gutterRange = { [weak self] first, last, column in self?.gutterRange(first: first, last: last, column: column) }
            table.askT3 = { [weak self] selection, column in self?.askQuestion(selection, column: column) }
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
                          self.openEditor(table.reviewSelection, column: table.reviewColumn) else { NSSound.beep(); return }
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

        func update(_ next: ReviewSnapshot, review: ReviewSession, collapsed: Set<String>, reveal: Int, fontSize: CGFloat,
                    options: DiffPresentation) {
            guard let table, let scroll else { return }
            self.review = review
            let replaced = snapshot !== next
            let resizedText = self.fontSize != fontSize
            let changedOptions = self.options != options
            if replaced || self.collapsed != collapsed || resizedText || changedOptions {
                if replaced || self.collapsed != collapsed || changedOptions {
                    closeEditor()
                    table.clearSelection()
                }
                let previousRow = table.rows(in: scroll.documentVisibleRect).location
                let previous = rows?.location(previousRow)
                let anchor = previous.flatMap { snapshot?.files[$0.file].filename }
                prefetch?.cancel()
                preparedBlock = nil
                self.fontSize = fontSize
                if replaced || resizedText { layouts = DiffLineLayouts(fontSize: fontSize) }
                snapshot = next
                self.collapsed = collapsed
                self.options = options
                if changedOptions { table.selectionColumn = options.split ? .new : .unified }
                rows = DiffRows(next, collapsed: collapsed, options: options)
                if options.wraps {
                    nowrapWidth = 0
                } else {
                    let columns = zip(next.columns, next.lineDigits).map { columns, digits in (columns.max() ?? 0) + digits }
                    let width = CGFloat(columns.max() ?? 0) * CodeTheme.advance(for: fontSize) + 64
                    nowrapWidth = ceil(width)
                }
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
            guard let table, let column = table.tableColumns.first, let scroll, snapshot != nil else { return }
            let viewportWidth = scroll.contentSize.width
            let width = options.split ? viewportWidth : max(viewportWidth, nowrapWidth)
            if abs(column.width - width) > 0.5 { column.width = width }
            scroll.setSplitHorizontalContentWidth(options.split && !options.wraps ? nowrapWidth : 0)
            // Before the first layout the pane has no real width; wrapping to it would be wasted work.
            let next = options.wraps && viewportWidth >= 120 ? (options.split ? width / 2 : width) : 0
            let previous = paneWidth
            paneWidth = next
            if !reloading && previous != next { noteWrappedHeights(from: previous, to: next) }
            refreshHeaderSlices()
            updatePinnedHeader()
        }

        private func noteWrappedHeights(from old: CGFloat, to new: CGFloat) {
            guard let table, let snapshot, let rows, rows.count == table.numberOfRows else { return }
            // A line can change height only if it may be wider than the narrower of the two widths.
            let narrower = old == 0 || new == 0 ? max(old, new) : min(old, new)
            var changed = IndexSet()
            for (file, start) in rows.starts.enumerated() where !collapsed.contains(snapshot.files[file].filename) {
                let width = CodeTheme.wrapWidth(rowWidth: narrower, digits: snapshot.lineDigits[file], fontSize: fontSize)
                let limit = width / CodeTheme.advance(for: fontSize)
                for line in 0..<rows.lineCount(file: file, snapshot: snapshot) {
                    guard let display = rows.line(file: file, offset: line, snapshot: snapshot) else { continue }
                    let bound = max(display.old.map { snapshot.columns[file][$0] } ?? 0,
                                    display.new.map { snapshot.columns[file][$0] } ?? 0)
                    if CGFloat(bound) > limit { changed.insert(start + 1 + line) }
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
            guard let display = rows.line(file: loc.file, offset: loc.line, snapshot: snapshot),
                  let index = display.index(in: .unified) else {
                if loc.line >= 0, let asset = snapshot.files[loc.file].asset { return asset.rowHeight }
                return CodeTheme.fileHeaderHeight
            }
            if snapshot.lines[loc.file][index].kind == .hunk { return CodeTheme.separatorHeight(fontSize: fontSize) }
            let width = CodeTheme.wrapWidth(rowWidth: paneWidth, digits: snapshot.lineDigits[loc.file], fontSize: fontSize)
            var lines = 1
            if paneWidth > 0 {
                lines = layouts.lineCount(file: loc.file, line: index, snapshot: snapshot, width: width)
                if let old = display.old, old != index {
                    lines = max(lines, layouts.lineCount(file: loc.file, line: old, snapshot: snapshot, width: width))
                }
            }
            let code = CodeTheme.diffRowHeight(lines: lines, fontSize: fontSize)
            return code + (editor?.row == row ? InlineReviewComposer.height : 0)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows?.count ?? 0 }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            guard let line = patchLine(at: row, column: .unified) else { return false }
            return line.old != nil || line.new != nil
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
                    guard let loc = rows.location(next),
                          let display = rows.line(file: loc.file, offset: loc.line, snapshot: snapshot),
                          let line = display.index(in: .unified) else { continue }
                    _ = layouts.layout(file: loc.file, line: line, snapshot: snapshot)
                }
            }
        }

        /// The selected lines of one file, quoted for an Ask T3 question.
        private func askQuestion(_ selection: IndexSet, column: DiffColumn) -> String? {
            guard item?.local == nil, UserDefaults.standard.bool(forKey: "t3MCPEnabled"), T3MCP.executable != nil,
                  let snapshot, let rows, let first = selection.first,
                  let start = rows.location(first) else { return nil }
            let picked = selection.compactMap { row in
                rows.location(row)?.file == start.file ? patchLine(at: row, column: column) : nil
            }
            guard !picked.isEmpty else { return nil }
            let path = snapshot.files[start.file].filename
            var place = "selected lines"
            if let range = PatchLine.commentRange(picked[...], on: forcedSide(column)) {
                let side = range.side == .left ? "old" : "new"
                let low = range.lines.lowerBound, high = range.lines.upperBound
                place = low == high ? "\(side) line \(low)" : "\(side) lines \(low)–\(high)"
            }
            var code: [String] = []
            for line in picked {
                code.append(line.text)
            }
            return "About \(path), \(place):\n\n```diff\n" + code.joined(separator: "\n") + "\n```\n\n"
        }

        private func forcedSide(_ column: DiffColumn) -> ReviewLineRange.Side? {
            switch column {
            case .unified: nil
            case .old: .left
            case .new: .right
            }
        }

        private func commentTarget(_ selection: IndexSet, column: DiffColumn) -> FileCommentTarget? {
            guard let item, let snapshot, let first = selection.first, let last = selection.last,
                  last - first + 1 == selection.count,
                  let start = rows?.location(first), rows?.location(last)?.file == start.file else { return nil }
            let lines = selection.compactMap { patchLine(at: $0, column: column) }
            guard lines.count == selection.count,
                  let range = PatchLine.commentRange(lines[...], on: forcedSide(column)) else { return nil }
            return review?.commentTarget(path: snapshot.files[start.file].filename, range: range, item: item)
        }

        private func patchLine(at row: Int, column: DiffColumn) -> PatchLine? {
            guard let snapshot, let rows, let location = rows.location(row),
                  let index = rows.line(file: location.file, offset: location.line, snapshot: snapshot)?.index(in: column) else { return nil }
            let line = snapshot.lines[location.file][index]
            return line.old != nil || line.new != nil ? line : nil
        }

        private func gutterRange(first: Int, last: Int, column: DiffColumn) -> IndexSet? {
            guard let rows, let start = rows.location(first), patchLine(at: first, column: column) != nil else { return nil }
            let direction = last >= first ? 1 : -1
            var end = first
            while end != last {
                let next = end + direction
                guard rows.location(next)?.file == start.file, patchLine(at: next, column: column) != nil else { break }
                end = next
            }
            return IndexSet(integersIn: min(first, end)...max(first, end))
        }

        @discardableResult private func openEditor(_ selection: IndexSet, column: DiffColumn) -> Bool {
            guard editor == nil, let row = selection.last, let target = commentTarget(selection, column: column), let table else { return false }
            editor = (row, InlineReviewDraft(target: target))
            table.selectionColumn = column
            table.setGutterSelection(selection)
            table.editorOpen = true
            updateEditorHeight(row)
            table.scrollRowToVisible(row)
            return true
        }

        private func closeEditor() {
            guard let row = editor?.row else { return }
            editor = nil
            table?.editorOpen = false
            updateEditorHeight(row)
            table?.clearSelection()
        }

        private func updateEditorHeight(_ row: Int) {
            guard let table, row < table.numberOfRows else { return }
            if let view = table.rowView(atRow: row, makeIfNecessary: false) as? DiffTextRow {
                configureEditor(view, row: row)
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
            }
        }

        private func configureEditor(_ view: DiffTextRow, row: Int) {
            guard let editor, editor.row == row, let item, let client, let table else {
                view.setComposer(nil)
                return
            }
            let quote = askQuestion(table.selectedRowIndexes, column: table.selectionColumn)
            let draft = editor.draft
            view.setComposer(InlineReviewComposer(draft: draft, item: item, client: client, dismiss: { [weak self] in
                guard self?.editor?.draft === draft else { return }
                self?.closeEditor()
            }, ask: quote.map { context in
                { [weak self] text in
                    self?.closeEditor()
                    self?.review?.askAbout(context + text)
                }
            }))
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
            header.markViewed = { review.toggleViewed(path, item: item, client: client, extend: NSEvent.modifierFlags.contains(.shift)) }
            let target = review.commentTarget(path: path, range: nil, item: item)
            header.commentButton.isEnabled = target != nil
            header.commentButton.isHidden = item.local != nil
            header.viewedButton.toolTip = item.local == nil ? "Mark this file as viewed on GitHub" : "Mark this version of the file as viewed"
            header.comment = { review.fileComment = target }
        }

        private func configureHeader(_ header: DiffHeader, file index: Int) {
            guard let snapshot, let review else { return }
            let file = snapshot.files[index]
            let isCollapsed = collapsed.contains(file.filename)
            header.configure(path: file.filename, status: file.status, collapsed: isCollapsed,
                             additions: file.additions, deletions: file.deletions, tag: snapshot.tag(at: index))
            header.fold = { review.fileFolds[file.filename] = !isCollapsed }
            header.openFile = { review.reveal(file.filename); review.mode = .source; review.singleFile = true }
            configureActions(header, path: file.filename)
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            guard let snapshot, let rows, let loc = rows.location(row) else { return nil }
            if rows.isGap(row) {
                let id = NSUserInterfaceItemIdentifier("diffGapRow")
                let view = tableView.makeView(withIdentifier: id, owner: self) as? DiffGapRow ?? DiffGapRow()
                view.identifier = id
                return view
            }
            guard let display = rows.line(file: loc.file, offset: loc.line, snapshot: snapshot),
                  let index = display.index(in: .unified) else {
                let id = NSUserInterfaceItemIdentifier("diffHeaderRow")
                let view = tableView.makeView(withIdentifier: id, owner: self) as? DiffHeaderRow ?? DiffHeaderRow()
                view.identifier = id
                return view
            }
            let id = NSUserInterfaceItemIdentifier("diffTextRow")
            let view = tableView.makeView(withIdentifier: id, owner: self) as? DiffTextRow ?? DiffTextRow()
            view.identifier = id
            prepareNearbyRows(row, snapshot: snapshot)
            func code(_ index: Int, column: DiffColumn) -> DiffTextRow.Code {
                let patch = snapshot.lines[loc.file][index]
                return DiffTextRow.Code(layout: layouts.layout(file: loc.file, line: index, snapshot: snapshot, column: column),
                                        kind: patch.kind, fill: patch.fill)
            }
            let line = snapshot.lines[loc.file][index]
            let columns: [DiffColumn: DiffTextRow.Code]
            if options.split && !display.spansColumns {
                var split: [DiffColumn: DiffTextRow.Code] = [:]
                if let old = display.old { split[.old] = code(old, column: .old) }
                if let new = display.new { split[.new] = code(new, column: .new) }
                columns = split
            } else {
                columns = [.unified: code(index, column: .unified)]
            }
            let commentable = item?.local == nil && (line.old != nil || line.new != nil)
            view.display(columns, text: line.spokenLabel, digits: snapshot.lineDigits[loc.file],
                         fontSize: fontSize, wraps: options.wraps, commentable: commentable)
            view.toolTip = line.coordinates
            configureEditor(view, row: row)
            view.setAccessibilityCustomActions(commentable ? [NSAccessibilityCustomAction(name: "Comment on line") { [weak self] in
                self?.openEditor(IndexSet(integer: row), column: columns[.unified] != nil ? .unified : columns[.new] != nil ? .new : .old) ?? false
            }] : [])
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
                    .padding(.leading, CodeTheme.codeStart(snapshot.lineDigits[loc.file], fontSize: fontSize))
                    .padding(.vertical, 10).padding(.trailing, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
            }
            if !snapshot.lines[loc.file].isEmpty, rows.lineCount(file: loc.file, snapshot: snapshot) == 0 {
                return NSHostingView(rootView: Text("Whitespace-only changes hidden").font(.caption)
                    .foregroundStyle(Ink.dim).padding(.leading, 14).frame(maxWidth: .infinity, alignment: .leading))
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
    private let oldScroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 140, height: 14))
    private let newScroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 140, height: 14))
    private var splitHorizontalContentWidth: CGFloat = 0
    /// Where the visible diff starts below the header and controls drawn over it.
    var pinnedTop: CGFloat = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        headerClip.clipsToBounds = true
        headerClip.isHidden = true
        headerClip.addSubview(pinnedHeader)
        addSubview(headerClip, positioned: .above, relativeTo: contentView)
        for scroller in [oldScroller, newScroller] {
            scroller.isHidden = true
            scroller.scrollerStyle = .overlay
            scroller.target = self
            scroller.action = #selector(scrollLane)
            addSubview(scroller, positioned: .above, relativeTo: contentView)
        }
        oldScroller.setAccessibilityLabel("Scroll old code horizontally")
        newScroller.setAccessibilityLabel("Scroll new code horizontally")
    }

    required init?(coder: NSCoder) { nil }

    func setSplitHorizontalContentWidth(_ width: CGFloat) {
        if splitHorizontalContentWidth != width { splitHorizontalContentWidth = width }
        positionLaneScrollers()
    }

    private func positionLaneScrollers() {
        guard let table = documentView as? DiffTable else { return }
        let clip = contentView.frame
        let half = floor(clip.width / 2)
        let limit = max(0, splitHorizontalContentWidth - half)
        table.setHorizontalLimit(limit)
        for (column, scroller) in [(DiffColumn.old, oldScroller), (.new, newScroller)] {
            scroller.isHidden = limit == 0
            guard limit > 0 else { continue }
            let x = clip.minX + (column == .new ? half : 0)
            let y = isFlipped ? clip.maxY - 14 : clip.minY
            let frame = NSRect(x: x, y: y, width: half, height: 14)
            if scroller.frame != frame { scroller.frame = frame }
            scroller.knobProportion = half / splitHorizontalContentWidth
            scroller.doubleValue = table.horizontalOffset(for: column) / limit
        }
    }

    @objc private func scrollLane(_ sender: NSScroller) {
        guard let table = documentView as? DiffTable else { return }
        let column: DiffColumn = sender === oldScroller ? .old : .new
        table.setHorizontalOffset(CGFloat(sender.doubleValue) * table.horizontalLimit, for: column)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let table = documentView as? DiffTable, table.horizontalLimit > 0 else {
            super.scrollWheel(with: event)
            return
        }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let shifted = event.modifierFlags.contains(.shift) && dx == 0
        guard shifted || abs(dx) > abs(dy) else { super.scrollWheel(with: event); return }
        let x = contentView.convert(event.locationInWindow, from: nil).x
        let column: DiffColumn = x < contentView.bounds.midX ? .old : .new
        let delta = (shifted ? dy : dx) * (event.hasPreciseScrollingDeltas ? 1 : 12)
        table.setHorizontalOffset(table.horizontalOffset(for: column) - delta, for: column)
        positionLaneScrollers()
    }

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
        positionLaneScrollers()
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
    private(set) var horizontalLimit: CGFloat = 0
    private var horizontalOffsets: [DiffColumn: CGFloat] = [:]

    func horizontalOffset(for column: DiffColumn) -> CGFloat { horizontalOffsets[column] ?? 0 }

    func setHorizontalLimit(_ limit: CGFloat) {
        guard limit != horizontalLimit else { return }
        horizontalLimit = limit
        for column in [DiffColumn.old, .new] { setHorizontalOffset(horizontalOffset(for: column), for: column) }
    }

    func setHorizontalOffset(_ value: CGFloat, for column: DiffColumn) {
        let next = min(max(0, value), horizontalLimit)
        guard next != horizontalOffset(for: column) else { return }
        horizontalOffsets[column] = next
        let visible = rows(in: visibleRect)
        guard visible.location != NSNotFound else { return }
        for row in visible.location..<NSMaxRange(visible) {
            rowView(atRow: row, makeIfNecessary: false)?.needsDisplay = true
        }
    }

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
        let point = convert(event.locationInWindow, from: nil)
        hoveredRow = row(at: point)
        guard hoveredRow >= 0, let view = rowView(atRow: hoveredRow, makeIfNecessary: false) as? DiffTextRow else {
            NSCursor.arrow.set()
            return
        }
        let local = view.convert(point, from: self)
        if codeForRow?(hoveredRow, view.column(at: local)) != nil, !view.isOverComposer(local) {
            (view.isGutter(local) && !editorOpen ? NSCursor.pointingHand : NSCursor.iBeam).set()
        } else if !view.isOverComposer(local) {
            NSCursor.arrow.set()
        }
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
        view.needsDisplay = true
    }

    var commentTarget: ((IndexSet, DiffColumn) -> FileCommentTarget?)?
    var compose: ((IndexSet, DiffColumn) -> Void)?
    var cancelEditor: (() -> Bool)?
    var gutterRange: ((Int, Int, DiffColumn) -> IndexSet?)?
    var codeForRow: ((Int, DiffColumn) -> String?)?
    var editorOpen = false
    var selectionColumn = DiffColumn.unified {
        didSet {
            if oldValue != selectionColumn, let first = selectedRowIndexes.first, let last = selectedRowIndexes.last {
                redrawText(first...last)
            }
        }
    }
    private(set) var textColumn = DiffColumn.unified
    var reviewColumn: DiffColumn { textSelection?.isEmpty == false ? textColumn : selectionColumn }
    private enum Drag {
        case gutter(anchor: Int)
        case text(anchor: DiffTextPosition)
    }
    private var drag: Drag?
    private var gutterAnchor: Int?
    private(set) var textSelection: DiffTextSelection? {
        didSet {
            if oldValue != textSelection {
                redrawText(oldValue?.rows)
                redrawText(textSelection?.rows)
            }
        }
    }
    var reviewSelection: IndexSet {
        if let textSelection, !textSelection.isEmpty { return IndexSet(integersIn: textSelection.rows) }
        return selectedRowIndexes
    }

    func setGutterSelection(_ selection: IndexSet) {
        textSelection = nil
        selectRowIndexes(selection, byExtendingSelection: false)
    }

    func clearSelection() {
        textSelection = nil
        gutterAnchor = nil
        deselectAll(nil)
    }

    private func redrawText(_ range: ClosedRange<Int>?) {
        guard let range else { return }
        let visible = rows(in: visibleRect)
        guard visible.location != NSNotFound else { return }
        let low = max(visible.location, range.lowerBound), high = min(NSMaxRange(visible), range.upperBound + 1)
        guard low < high else { return }
        for row in low..<high {
            rowView(atRow: row, makeIfNecessary: false)?.needsDisplay = true
        }
    }
    /// Opens the references panel for a name, like clicking a symbol on GitHub.
    var findReferences: ((String) -> Void)?
    private var menuName: String?

    /// The name under a point in the table, if the point is on code.
    func name(at point: NSPoint) -> String? {
        let row = row(at: point)
        guard row >= 0, let view = rowView(atRow: row, makeIfNecessary: false) as? DiffTextRow else { return nil }
        return view.name(at: view.convert(point, from: self))
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        guard row >= 0, let view = rowView(atRow: row, makeIfNecessary: false) as? DiffTextRow else {
            if !editorOpen { clearSelection() }
            super.mouseDown(with: event)
            return
        }
        let local = view.convert(point, from: self)
        let column = view.column(at: local)
        if event.modifierFlags.contains(.command), let name = view.name(at: local) {
            findReferences?(name)
            return
        }
        if view.isOverComposer(local) { return }
        guard let code = codeForRow?(row, column) else {
            if !editorOpen { clearSelection() }
            return
        }
        window?.makeFirstResponder(self)
        if view.isGutter(local), !editorOpen {
            let first = event.modifierFlags.contains(.shift) && column == selectionColumn ? gutterAnchor ?? row : row
            if column != selectionColumn { deselectAll(nil) }
            selectionColumn = column
            gutterAnchor = first
            drag = .gutter(anchor: first)
            if let selection = gutterRange?(first, row, column) { setGutterSelection(selection) }
        } else if let position = textPosition(at: point, column: column) {
            if !editorOpen { deselectAll(nil) }
            let first = event.modifierFlags.contains(.shift) && column == textColumn ? textSelection?.anchor ?? position : position
            if column != textColumn { textSelection = nil }
            textColumn = column
            drag = .text(anchor: first)
            textSelection = DiffTextSelection(anchor: first, head: position)
            if event.clickCount == 2, let word = (code as NSString).rangeOfWord(at: position.offset) {
                let start = DiffTextPosition(row: row, offset: word.location)
                textSelection = DiffTextSelection(anchor: start, head: DiffTextPosition(row: row, offset: NSMaxRange(word)))
            } else if event.clickCount >= 3 {
                let start = DiffTextPosition(row: row, offset: 0)
                textSelection = DiffTextSelection(anchor: start, head: DiffTextPosition(row: row, offset: code.utf16.count))
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { super.mouseDragged(with: event); return }
        autoscroll(with: event)
        let point = convert(event.locationInWindow, from: nil)
        switch drag {
        case let .gutter(anchor):
            let destination = row(at: point)
            if destination >= 0, let selection = gutterRange?(anchor, destination, selectionColumn) { setGutterSelection(selection) }
        case let .text(anchor):
            if let head = textPosition(at: point, column: textColumn) { textSelection = DiffTextSelection(anchor: anchor, head: head) }
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { super.mouseUp(with: event); return }
        self.drag = nil
        if case .gutter = drag { compose?(selectedRowIndexes, selectionColumn) }
    }

    private func textPosition(at point: NSPoint, column: DiffColumn) -> DiffTextPosition? {
        let row = row(at: point)
        guard row >= 0, let view = rowView(atRow: row, makeIfNecessary: false) as? DiffTextRow,
              codeForRow?(row, column) != nil,
              let offset = view.textOffset(at: view.convert(point, from: self), column: column) else { return nil }
        return DiffTextPosition(row: row, offset: offset)
    }

    override func cancelOperation(_ sender: Any?) {
        if cancelEditor?() == true { return }
        clearSelection()
    }

    /// Returns the question text for the selected lines when T3 is set up, nil otherwise.
    var askT3: ((IndexSet, DiffColumn) -> String?)?
    private var selectedQuestion: String?
    private var menuSelection = IndexSet()
    private var menuColumn = DiffColumn.unified
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let clicked = row(at: point)
        guard clicked >= 0, let view = rowView(atRow: clicked, makeIfNecessary: false) as? DiffTextRow else { return nil }
        menuColumn = view.column(at: view.convert(point, from: self))
        guard codeForRow?(clicked, menuColumn) != nil else { return nil }
        let selected = reviewSelection
        menuSelection = menuColumn == reviewColumn && selected.contains(clicked) ? selected : IndexSet(integer: clicked)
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
        entry.isEnabled = !editorOpen && commentTarget?(menuSelection, menuColumn) != nil
        selectedQuestion = askT3?(menuSelection, menuColumn)
        if selectedQuestion != nil {
            let ask = menu.addItem(withTitle: "Ask T3 about selected lines…", action: #selector(askSelection), keyEquivalent: "")
            ask.target = self
        }
        let copy = menu.addItem(withTitle: "Copy", action: #selector(copyFromMenu), keyEquivalent: "")
        copy.target = self
        return menu
    }

    @objc private func copyFromMenu() {
        if textSelection?.isEmpty == false, menuColumn == textColumn, menuSelection == reviewSelection { copy(nil) }
        else if let text = copyRows?(menuSelection, menuColumn), !text.isEmpty { copyReviewValue(text) }
    }

    @objc private func findMenuName() {
        if let menuName { findReferences?(menuName) }
    }

    @objc private func askSelection() {
        if let selectedQuestion { askQuestion?(selectedQuestion) }
    }
    var askQuestion: ((String) -> Void)?

    @objc private func commentSelection() {
        compose?(menuSelection, menuColumn)
    }
    var copyRows: ((IndexSet, DiffColumn) -> String)?
    @objc func copy(_ sender: Any?) {
        let selection = textSelection
        let text = if let selection, !selection.isEmpty, let codeForRow {
            selection.copy { codeForRow($0, textColumn) }
        } else {
            copyRows?(selectedRowIndexes, selectionColumn) ?? ""
        }
        guard !text.isEmpty else { return }
        copyReviewValue(text)
    }
}

/// Draw directly into AppKit's virtualized row. A text field or a second backing
/// layer for every code line adds layout and compositing work during fast scrolling.
private final class DiffTextRow: NSTableRowView {
    struct Code {
        let layout: DiffLineLayout
        let kind: PatchLine.Kind
        let fill: NSColor?
    }

    override var needsUpdateConstraints: Bool { get { false } set {} }
    private var columns: [DiffColumn: Code] = [:]
    private var wrapped: [DiffColumn: (width: CGFloat, lines: [CTLine])] = [:]
    private var digits = CodeTheme.numberColumns
    private var fontSize = CodeTheme.defaultFontSize
    private var wraps = true
    private var commentable = false
    private var composer: NSHostingView<InlineReviewComposer>?
    private var table: DiffTable? { superview as? DiffTable }
    private var gutterWidth: CGFloat { CodeTheme.gutterWidth(digits, fontSize: fontSize) }
    private var codeStart: CGFloat { CodeTheme.codeStart(digits, fontSize: fontSize) }
    private var step: CGFloat { CodeTheme.lineHeight(for: fontSize) }
    private var split: Bool { columns[.unified] == nil }
    private var laneWidth: CGFloat { split ? floor(bounds.width / 2) : bounds.width }
    private var showsBubble: Bool {
        guard let table, !table.editorOpen else { return false }
        let row = table.row(for: self)
        return commentable && row >= 0 && (row == table.hoveredRow || row == table.selectionEnd)
    }

    func setComposer(_ content: InlineReviewComposer?) {
        if let content {
            if composer?.rootView.draft === content.draft { return }
            composer?.removeFromSuperview()
            let view = NSHostingView(rootView: content)
            composer = view
            addSubview(view)
        } else {
            guard let composer else { return }
            composer.removeFromSuperview()
            self.composer = nil
        }
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        guard let composer else { return }
        let start = gutterWidth + originX(table?.selectionColumn ?? .unified)
        composer.frame = NSRect(x: start, y: max(0, isFlipped ? bounds.height - InlineReviewComposer.height : 0),
                                width: max(0, laneWidth - gutterWidth), height: InlineReviewComposer.height)
    }

    func isOverComposer(_ point: NSPoint) -> Bool { composer?.frame.contains(point) == true }
    func column(at point: NSPoint) -> DiffColumn { split ? (point.x < laneWidth ? .old : .new) : .unified }
    private func originX(_ column: DiffColumn) -> CGFloat { column == .new ? laneWidth : 0 }

    func isGutter(_ point: NSPoint) -> Bool {
        let column = column(at: point)
        return point.x - originX(column) < gutterWidth || (showsBubble && bubble(in: column).contains(point))
    }

    private func bubble(in column: DiffColumn) -> NSRect {
        NSRect(x: originX(column) + gutterWidth - 7,
               y: isFlipped ? (step - 14) / 2 : bounds.height - (step + 14) / 2, width: 14, height: 14)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setComposer(nil)
    }

    func display(_ columns: [DiffColumn: Code], text: String, digits: Int, fontSize: CGFloat, wraps: Bool, commentable: Bool) {
        self.columns = columns
        self.digits = digits
        self.fontSize = fontSize
        self.wraps = wraps
        self.commentable = commentable
        wrapped.removeAll(keepingCapacity: true)
        setAccessibilityLabel(text)
        needsDisplay = true
    }

    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if let code = columns[.unified], code.kind == .hunk {
            drawSeparator(code.layout, start: gutterWidth + 8, context: context)
            return
        }

        let shown: [DiffColumn] = split ? [.old, .new] : [.unified]
        for column in shown {
            let frame = NSRect(x: originX(column), y: 0, width: laneWidth, height: bounds.height)
            guard dirtyRect.intersects(frame) else { continue }
            guard let code = columns[column] else { drawSpacer(in: frame, context: context); continue }
            let selected = isSelected && (table?.selectionColumn ?? .unified) == column
            draw(code, in: frame, column: column, selected: selected, context: context)
        }
        if split {
            CodeTheme.headerRule.setFill()
            NSRect(x: laneWidth - 0.5, y: 0, width: 1, height: bounds.height).intersection(dirtyRect).fill()
        }
    }

    private func draw(_ code: Code, in frame: NSRect, column: DiffColumn, selected: Bool, context: CGContext) {
        context.saveGState()
        context.clip(to: frame)
        defer { context.restoreGState() }
        if let fill = selected ? CodeTheme.lineSelection : code.fill {
            fill.setFill()
            frame.fill()
            (selected ? CodeTheme.gutterSelection : code.kind.gutterFill).setFill()
            NSRect(x: frame.minX, y: 0, width: gutterWidth, height: frame.height).fill()
        }
        let edge = NSRect(x: frame.minX, y: 0, width: CodeTheme.edge, height: frame.height)
        if selected {
            CodeTheme.selectionEdge.setFill()
            edge.fill()
        } else {
            code.kind.drawEdge(in: edge, flipped: isFlipped)
        }

        let pieces = pieces(for: code.layout, column: column)
        let offset = table?.horizontalOffset(for: column) ?? 0
        let start = frame.minX + codeStart - offset
        let body = NSRect(x: frame.minX + gutterWidth, y: 0, width: max(0, frame.width - gutterWidth), height: frame.height)
        context.saveGState()
        context.clip(to: body)
        if !code.layout.emphasis.isEmpty, code.kind == .addition || code.kind == .deletion {
            paint(code.layout.emphasis, pieces: pieces, x: start, fill: code.kind.wordFill, inline: true)
        }
        if let table, table.textColumn == column,
           let selection = table.textSelection?.range(in: table.row(for: self), length: code.layout.textLength) {
            paint([selection], pieces: pieces, x: start, fill: CodeTheme.textSelection, inline: false)
        }
        context.restoreGState()
        context.saveGState()
        context.textMatrix = .identity
        context.setShouldSmoothFonts(false)
        if isFlipped {
            context.translateBy(x: 0, y: frame.height)
            context.scaleBy(x: 1, y: -1)
        }
        let font = CodeTheme.font(size: fontSize)
        let baseline = frame.height - step + ((step - (font.ascender - font.descender)) / 2 - font.descender).rounded()
        context.textPosition = CGPoint(x: frame.minX + CodeTheme.inset(for: fontSize), y: baseline)
        CTLineDraw(selected ? code.layout.selectedGutter : code.layout.gutter, context)
        context.clip(to: body)
        for (index, piece) in pieces.enumerated() {
            context.textPosition = CGPoint(x: start, y: baseline - CGFloat(index) * step)
            CTLineDraw(piece, context)
        }
        context.restoreGState()
        if showsBubble && (selected || column == bubbleColumn) { drawCommentButton(in: column) }
    }

    private var bubbleColumn: DiffColumn {
        guard let table, let window else { return .unified }
        if table.selectionEnd == table.row(for: self) { return table.selectionColumn }
        return column(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func drawSpacer(in frame: NSRect, context: CGContext) {
        CodeTheme.color(0x1C1C1C).setFill()
        frame.fill()
        context.saveGState()
        context.clip(to: NSRect(x: frame.minX + gutterWidth, y: 0, width: max(0, frame.width - gutterWidth), height: frame.height))
        context.setStrokeColor(CodeTheme.color(0x2A2A2A).cgColor)
        context.setLineWidth(1)
        var x = frame.minX - frame.height
        while x < frame.maxX {
            context.move(to: CGPoint(x: x, y: frame.minY))
            context.addLine(to: CGPoint(x: x + frame.height, y: frame.maxY))
            x += 6
        }
        context.strokePath()
        context.restoreGState()
    }

    private func pieces(for line: DiffLineLayout, column: DiffColumn) -> [CTLine] {
        if !wraps { return [line.body] }
        let width = CodeTheme.wrapWidth(rowWidth: laneWidth, digits: digits, fontSize: fontSize)
        if let existing = wrapped[column], existing.width == width { return existing.lines }
        let pieces = line.lines(width: width)
        wrapped[column] = (width, pieces)
        return pieces
    }

    func textOffset(at point: NSPoint, column: DiffColumn) -> Int? {
        guard let code = columns[column], code.kind != .hunk, !isOverComposer(point) else { return nil }
        let pieces = pieces(for: code.layout, column: column)
        let fromTop = isFlipped ? point.y : bounds.height - point.y
        let index = max(0, min(pieces.count - 1, Int(fromTop / step)))
        let piece = pieces[index]
        let span = CTLineGetStringRange(piece)
        let x = point.x - originX(column) - codeStart + (table?.horizontalOffset(for: column) ?? 0)
        if x <= 0 { return span.location }
        if x >= CTLineGetTypographicBounds(piece, nil, nil, nil) { return span.location + span.length }
        let offset = CTLineGetStringIndexForPosition(piece, CGPoint(x: x, y: 0))
        return offset == kCFNotFound ? nil : offset
    }

    func name(at point: NSPoint) -> String? {
        let column = column(at: point)
        guard let line = columns[column]?.layout, !isGutter(point),
              let offset = textOffset(at: point, column: column), offset < line.textLength else { return nil }
        return line.identifier(around: offset)
    }

    private func paint(_ ranges: [NSRange], pieces: [CTLine], x: CGFloat, fill: NSColor, inline: Bool) {
        fill.setFill()
        for (index, piece) in pieces.enumerated() {
            let span = CTLineGetStringRange(piece)
            let top = isFlipped ? CGFloat(index) * step : bounds.height - CGFloat(index + 1) * step
            for range in ranges {
                let overlap = NSIntersectionRange(range, NSRange(location: span.location, length: span.length))
                guard overlap.length > 0 else { continue }
                let x1 = CTLineGetOffsetForStringIndex(piece, overlap.location, nil)
                let x2 = CTLineGetOffsetForStringIndex(piece, NSMaxRange(overlap), nil)
                let box = NSRect(x: x + min(x1, x2), y: top + (inline ? (step - 15) / 2 : 0),
                                 width: abs(x2 - x1), height: inline ? 15 : step)
                if inline { NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).fill() }
                else { box.fill() }
            }
        }
    }

    private func drawSeparator(_ line: DiffLineLayout, start: CGFloat, context: CGContext) {
        let bar = NSRect(x: 8, y: 0, width: max(0, bounds.width - 16), height: bounds.height)
        CodeTheme.separatorFill.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 5, yRadius: 5).fill()
        DiffIcon.hunkBoth.image(size: 16, ink: 0x7A7A7A)
            .draw(in: NSRect(x: 16, y: (bounds.height - 16) / 2, width: 16, height: 16),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let available = bar.maxX - 10 - start
        var label = line.body
        if line.bodyWidth > available, available > 0 {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [
                .font: CodeTheme.separatorFont, .foregroundColor: CodeTheme.separatorText]))
            label = CTLineCreateTruncatedLine(line.body, Double(available), .end, ellipsis) ?? line.body
        }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(label, &ascent, &descent, nil)
        context.saveGState()
        context.textMatrix = .identity
        context.setShouldSmoothFonts(false)
        if isFlipped {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        context.textPosition = CGPoint(x: start, y: ((bounds.height - ascent - descent) / 2 + descent).rounded())
        CTLineDraw(label, context)
        context.restoreGState()
    }

    private func drawCommentButton(in column: DiffColumn) {
        let rect = bubble(in: column)
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        CodeTheme.selectionEdge.withAlphaComponent(0.2).setFill()
        shape.fill()
        CodeTheme.selectionEdge.withAlphaComponent(0.5).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        DiffIcon.plus.image(size: 12, ink: 0x81C8F8)
            .draw(in: rect.insetBy(dx: 1, dy: 1), from: .zero, operation: .sourceOver,
                  fraction: 1, respectFlipped: true, hints: nil)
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
    let fileButton = ChipButton(title: "View file", symbol: .file,
                                accessibilityName: "View full file")
    let viewedButton = ChipButton(title: "Viewed", symbol: .check, toggles: true)
    // A different glyph from the PR-level Comment in the toolbar, since this one targets the file.
    let commentButton = ChipButton(title: "Comment", symbol: .message,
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
        toggle.imageHugsTitle = false
        toggle.alignment = .left
        // Folders truncate from the left so the file name itself stays visible.
        (toggle.cell as? NSButtonCell)?.lineBreakMode = .byTruncatingHead
        toggle.font = .systemFont(ofSize: CodeTheme.fileLabelSize, weight: .regular)
        toggle.contentTintColor = NSColor(Ink.dim)
        toggle.target = self
        toggle.action = #selector(toggleFile)
        fileButton.target = self
        fileButton.action = #selector(showFile)
        fileButton.toolTip = "Open full file"
        stats.font = CodeTheme.font(size: CodeTheme.fileActionSize)
        viewedButton.target = self
        viewedButton.action = #selector(toggleViewed)
        viewedButton.toolTip = "Mark this file as viewed on GitHub"
        commentButton.target = self
        commentButton.action = #selector(commentOnFile)
        commentButton.toolTip = "Comment on this file. For a line comment, select diff rows and Control-click."
        actionDivider.wantsLayer = true
        actionDivider.layer?.backgroundColor = CodeTheme.headerRule.cgColor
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
        for chip in [commentButton, fileButton] where !chip.isHidden {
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
                              width: min(available, toggle.intrinsicContentSize.width + 2), height: bounds.height)
    }

    func configure(path: String, status: String, collapsed: Bool, additions: Int, deletions: Int,
                   tag: (title: String, tint: UInt32)? = nil) {
        needsLayout = true
        toggle.setAccessibilityLabel(path)
        toggle.setAccessibilityValue(collapsed ? "Collapsed" : "Expanded")
        toggle.image = (collapsed ? DiffIcon.right : .down).image(size: 16, ink: 0xA1A1A1)
        let (icon, color): (DiffIcon, UInt32) = switch status {
        case "added": (.added, 0x07C480)
        case "removed": (.removed, 0xFF2E3F)
        case "renamed": (.renamed, 0x3569A6)
        default: (.modified, 0x3569A6)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: CodeTheme.fileLabelSize), .foregroundColor: CodeTheme.headerText,
        ]
        let iconAttachment = NSTextAttachment()
        iconAttachment.image = icon.image(size: 16, ink: color)
        iconAttachment.bounds = NSRect(x: 0, y: -3, width: 16, height: 16)
        let title = NSMutableAttributedString(string: "   ", attributes: attributes)
        title.append(NSAttributedString(attachment: iconAttachment))
        title.append(NSAttributedString(string: "  " + path, attributes: attributes))
        // In a grouped list, name the file's section after the path so it survives truncation.
        if let tag {
            title.append(NSAttributedString(string: "   " + tag.title, attributes: [
                .font: NSFont.systemFont(ofSize: CodeTheme.fileActionSize, weight: .medium),
                .foregroundColor: CodeTheme.color(tag.tint),
            ]))
        }
        toggle.attributedTitle = title
        toggle.toolTip = (collapsed ? "Expand " : "Collapse ") + path
        toggle.setAccessibilityHelp(status.capitalized)
        let counts = NSMutableAttributedString(string: "+\(additions)", attributes: [.foregroundColor: CodeTheme.additionStat])
        counts.append(NSAttributedString(string: " −\(deletions)", attributes: [.foregroundColor: CodeTheme.deletionStat]))
        counts.addAttribute(.font, value: CodeTheme.font(size: CodeTheme.fileActionSize),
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
    private let symbol: DiffIcon
    private let toggles: Bool
    /// Icon only; the title moves to the tooltip and accessibility label.
    var compact = false {
        didSet { if compact != oldValue { invalidateIntrinsicContentSize(); needsDisplay = true } }
    }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    init(title: String, symbol: DiffIcon, toggles: Bool = false, accessibilityName: String? = nil) {
        self.symbol = symbol
        self.toggles = toggles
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
        NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: CodeTheme.fileActionSize),
                                                       .foregroundColor: tint])
    }
    private var tint: NSColor {
        if on { return CodeTheme.additionStat }
        return hovered && isEnabled ? CodeTheme.headerText : CodeTheme.mutedText
    }
    override var intrinsicContentSize: NSSize {
        compact ? NSSize(width: 30, height: 28) : NSSize(width: ceil(label.size().width) + 36, height: 28)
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
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0), xRadius: 6, yRadius: 6)
        if hovered && isEnabled || isHighlighted {
            NSColor.white.withAlphaComponent(isHighlighted ? 0.10 : 0.04).setFill()
            shape.fill()
        }
        let alpha: CGFloat = isEnabled ? 1 : 0.4
        var x: CGFloat = compact ? (bounds.width - 16) / 2 : 8
        let iconRect = NSRect(x: x, y: (bounds.height - 16) / 2, width: 16, height: 16)
        if toggles {
            let box = NSBezierPath(roundedRect: iconRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
            (on ? CodeTheme.color(0x1D2D23) : CodeTheme.color(0x212121)).setFill()
            box.fill()
            (on ? CodeTheme.additionNumber : CodeTheme.color(0x4F4F4F)).setStroke()
            box.stroke()
        }
        if !toggles || on {
            symbol.image(size: toggles ? 12 : 14, ink: on ? 0x00D492 : hovered && isEnabled ? 0xF5F5F5 : 0xA1A1A1)
                .draw(in: iconRect.insetBy(dx: toggles ? 2 : 1, dy: toggles ? 2 : 1), from: .zero,
                      operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        }
        x += 22
        guard !compact else { return }
        let text = label
        let size = text.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.cgContext.setAlpha(alpha)
        text.draw(at: NSPoint(x: x, y: ((bounds.height - size.height) / 2).rounded()))
        NSGraphicsContext.restoreGraphicsState()
    }
}
