import SwiftUI

/// The main content area in list layout: a scrollable, selectable table of
/// files showing a small thumbnail, filename, creation/modification dates and
/// size. Shares selection, drag-out and context-menu behavior with the grid.
struct BrowserListView: View {
    @Bindable var model: BrowserModel
    /// When false (e.g. the search field is focused), the list must not grab
    /// keyboard focus on appear, so typing in search is never interrupted.
    var canAutoFocus: Bool = true
    /// True while the toolbar search field holds keyboard focus. The list keeps
    /// its own `.onKeyPress` handlers mounted even then, so without this it
    /// would swallow keystrokes meant for the field — notably ⌘A, which the
    /// list would turn into "select all items" instead of letting the field
    /// select its text. When true, `handleKey` ignores everything.
    var searchFocused: Bool = false

    @FocusState private var listFocused: Bool
    /// Set when selection changes via a click, so the auto-scroll (used for
    /// keyboard navigation) doesn't yank a clicked, already-visible item.
    @State private var suppressNextScroll = false
    @State private var availableWidth: CGFloat = .infinity

    /// Vertical gap below each group (except the last) that separates adjacent
    /// sections when grouping is active, so sections read as distinct.
    private static let groupSpacing: CGFloat = 20

    /// Normalized zoom position in 0...1 across the grid's 90–320 range.
    private var zoomFraction: Double {
        (model.thumbnailSize - BrowserModel.minThumbnailSize)
            / (BrowserModel.maxThumbnailSize - BrowserModel.minThumbnailSize)
    }

    /// Row thumbnail size, derived from the shared zoom value so the toolbar
    /// slider scales list rows too. The grid's 90–320 range is mapped down to a
    /// compact 28–72 pt range that keeps rows readable.
    private var thumbSize: Double {
        28 + zoomFraction * (72 - 28)
    }

    /// Vertical padding around each row, scaled with the zoom so the smallest
    /// setting yields noticeably shorter rows (2 pt) and the largest stays
    /// comfortable (6 pt).
    private var rowVerticalPadding: Double {
        2 + zoomFraction * (6 - 2)
    }

    /// At the very smallest row size, rows show a file-type icon instead of a
    /// generated thumbnail — the thumbnail is too tiny to read there, and
    /// skipping it avoids the thumbnail work entirely at the most compact zoom.
    private var showsThumbnail: Bool {
        zoomFraction > 0.001
    }

    var body: some View {
        let items = model.displayedItems
        Group {
            if items.isEmpty {
                emptyState
                    // Fill the available area so the surrounding VStack keeps
                    // the filter bar pinned to the top instead of centering it
                    // vertically alongside a compact empty-state view.
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                  VStack(spacing: 0) {
                    // Pinned above the scroll view so the sortable column
                    // headers stay visible while the rows scroll underneath.
                    header
                    ScrollView {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            if model.grouping != .none {
                                let groups = model.groupedDisplayedItems
                                ForEach(Array(groups.enumerated()),
                                        id: \.element.id) { groupIndex, group in
                                    Section {
                                        // A collapsed section renders only its
                                        // header; its rows are hidden.
                                        if !model.isGroupCollapsed(group.id) {
                                            ForEach(group.entries) { entry in row(for: entry.item) }
                                        }
                                    } header: {
                                        sectionHeader(group)
                                    } footer: {
                                        // Gap below every group but the last.
                                        // A footer spans the full width and is
                                        // not pinned, so the next group's header
                                        // still sticks flush to the top.
                                        if groupIndex < groups.count - 1 {
                                            Color.clear.frame(height: Self.groupSpacing)
                                        }
                                    }
                                }
                            } else {
                                ForEach(items) { item in row(for: item) }
                            }
                        }
                        // Rebuild the stack when the grouped layout's shape
                        // set changes (a section appears/disappears — e.g. a
                        // rename reshuffles filename-prefix buckets) so the
                        // LazyVStack remeasures its scrollable extent instead of
                        // keeping a stale, too-short height that leaves the
                        // bottom groups unreachable. Keyed to the section SET
                        // only (ids + collapsed), not per-section counts, so
                        // deleting a row from a surviving section doesn't
                        // rebuild the list and reset the scroll to the top.
                        .id(model.groupLayoutSignature)
                    }
                    .onChange(of: model.selectedItem) { _, newValue in
                        if suppressNextScroll {
                            suppressNextScroll = false
                            return
                        }
                        // A delete repoints the selection onto the survivor
                        // already sitting in the trashed row's slot, so
                        // re-centering would jump the scroll. Honor the model's
                        // one-shot and skip this scroll. Cleared on the next
                        // runloop tick (not here) so the sibling
                        // `displayedSetRevision` handler — which fires for the
                        // same delete in an undefined order — still sees it set.
                        if model.suppressNextSelectionScroll {
                            DispatchQueue.main.async { model.suppressNextSelectionScroll = false }
                            return
                        }
                        if let newValue {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                proxy.scrollTo(newValue, anchor: .center)
                            }
                        }
                    }
                    // Keep the selection in view when the displayed set changes
                    // while the list stays mounted. Annotating the selected row
                    // under a Library filter that hides it (e.g. flagging under
                    // "Unmarked") auto-advances to the next item; the row
                    // removal and the new selection land in the same update
                    // pass, so an inline scroll resolves against the old layout
                    // and the LazyVStack snaps to the top. Defer a runloop tick
                    // so the successor row exists before we scroll to it. The
                    // selection is re-read in the deferred block so a rapid
                    // follow-up change wins. Snap (no animation): a filter change
                    // is a layout jump, not a cursor move.
                    //
                    // Keyed on `displayedSetRevision` (not `displayRevision`) so
                    // it fires only when the shown set actually changed. A pure
                    // annotation — flag, tag, color, hide, delete — under a view
                    // where the item stays visible (e.g. "All Media") leaves the
                    // set identical, so this never re-centers for those.
                    .onChange(of: model.displayedSetRevision) { _, _ in
                        // A delete changes the set AND repoints the selection
                        // onto the in-slot survivor; re-centering would jump the
                        // scroll. Skip for that one change.
                        guard !model.suppressNextSelectionScroll else { return }
                        guard let sel = model.selectedItem else { return }
                        DispatchQueue.main.async {
                            guard let current = model.selectedItem, current == sel else { return }
                            proxy.scrollTo(current, anchor: .center)
                        }
                    }
                  }
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onAppear {
                    if canAutoFocus && !model.isSearchFieldFocused { listFocused = true }
                }
                // Reclaim keyboard focus when the displayed set changes while
                // the list stays mounted. Annotating the selected row under a
                // Library filter that hides it (e.g. flagging under "Unmarked")
                // auto-advances the selection, but removing the old selected row
                // from the LazyVStack tears out the responder that held first
                // responder, so arrow keys go dead until the user clicks a row.
                // Re-asserting focus here keeps keyboard navigation flowing,
                // mirroring the viewer/tag-input reclaim below. Gated so it
                // never steals focus from the search field or while an overlay
                // owns the keyboard; deferred a tick so it runs after the list
                // has rebuilt its rows.
                .onChange(of: model.displayRevision) { _, _ in
                    guard canAutoFocus, !searchFocused,
                          !model.isViewerPresented, !model.isTagEntryActive else { return }
                    // Re-check the *live* search-focus flag at execution time:
                    // typing in the search field bumps `displayRevision`, and
                    // the captured `searchFocused` parameter can still be stale
                    // on the first keystroke/click. Reading the model here stops
                    // this deferred reclaim from stealing the field's focus the
                    // moment it's granted.
                    DispatchQueue.main.async {
                        guard !model.isSearchFieldFocused else { return }
                        listFocused = true
                    }
                }
                // Reclaim keyboard focus when the viewer closes. The list stays
                // mounted beneath the viewer overlay, so its `.onAppear` never
                // fires again on dismiss; without this the arrow keys stay dead
                // until the user clicks a row. Deferred a runloop tick so the
                // viewer has fully relinquished focus first.
                .onChange(of: model.isViewerPresented) { _, presented in
                    if !presented && canAutoFocus {
                        DispatchQueue.main.async { listFocused = true }
                    }
                }
                // Reclaim focus when the tag-input overlay closes (its text
                // field held first responder), so arrow-key navigation isn't
                // left dead until the user clicks a row.
                .onChange(of: model.showTagInput) { _, showing in
                    if !showing && canAutoFocus && !model.isViewerPresented {
                        DispatchQueue.main.async { listFocused = true }
                    }
                }
                .onKeyPress { press in handleKey(press) }
            }
        }
        .environment(\.listColumns, columns)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { availableWidth = geo.size.width }
                    .onChange(of: geo.size.width) { _, w in availableWidth = w }
            }
        )
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.hasActiveChipFilters && !model.scopedItems.isEmpty {
            ContentUnavailableView(
                "No Matching Files",
                systemImage: "line.3.horizontal.decrease.circle",
                description: Text("No files match the selected type/extension filters.")
            )
        } else if model.showFlaggedOnly {
            ContentUnavailableView(
                "No Flagged Files",
                systemImage: "flag",
                description: Text("Flag files with F to see them here, or turn off the flagged filter.")
            )
        } else if model.showHiddenOnly {
            ContentUnavailableView(
                "No Hidden Files",
                systemImage: "eye.slash",
                description: Text("Hide files with ⌫ to see them here, or pick All Media.")
            )
        } else if let tag = model.colorTagFilter {
            ContentUnavailableView(
                "No \(tag.displayName) Files",
                systemImage: tag.symbol,
                description: Text("Tag files with ⌃ and a number to see them here, or pick All Media.")
            )
        } else {
            ContentUnavailableView(
                "Nothing Here",
                systemImage: "photo.on.rectangle.angled",
                description: Text(model.mode == .folders
                    ? "This folder has no files."
                    : "The dropped folder has no files.")
            )
        }
    }

    /// Column header row, aligned with the row layout in `ListRowView`. Each
    /// header is a button: clicking sorts by that column, clicking the active
    /// column again flips the direction.
    private var columns: ListColumns {
        ListColumns.visible(width: availableWidth, thumbSize: thumbSize)
    }
    private var header: some View {
        HStack(spacing: ListRowMetrics.columnSpacing) {
            // Thumbnail + name share the leading flexible column.
            columnHeader("Name", sort: .name, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, thumbSize + ListRowMetrics.columnSpacing)
            if columns.contains(.type) {
                columnHeader("Type", sort: .type, alignment: .leading)
                    .frame(width: ListRowMetrics.typeWidth, alignment: .leading)
            }
            if columns.contains(.created) {
                columnHeader("Created", sort: .dateCreated, alignment: .leading)
                    .frame(width: ListRowMetrics.dateWidth, alignment: .leading)
            }
            if columns.contains(.modified) {
                columnHeader("Modified", sort: .dateModified, alignment: .leading)
                    .frame(width: ListRowMetrics.dateWidth, alignment: .leading)
            }
            if columns.contains(.size) {
                columnHeader("Size", sort: .size, alignment: .trailing)
                    .frame(width: ListRowMetrics.sizeWidth, alignment: .trailing)
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    /// A single clickable column header showing its title and, when it's the
    /// active sort column, a chevron for the direction.
    private func columnHeader(
        _ title: String,
        sort: SortOrder,
        alignment: HorizontalAlignment
    ) -> some View {
        let isActive = model.sortOrder == sort
        return Button {
            model.toggleSort(sort)
        } label: {
            HStack(spacing: 3) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                if isActive {
                    Image(systemName: model.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .contentShape(Rectangle())
            .foregroundStyle(isActive ? Color.primary : Color.secondary)
        }
        .buttonStyle(.plain)
        .help("Sort by \(title)")
    }

    private func dragURLs(for item: MediaItem) -> [URL] {
        if model.selectedItems.contains(item.id) {
            return model.selectedMediaItems.map(\.url)
        }
        return [item.url]
    }

    /// Arrow keys move the selection up/down the list; Shift extends a range.
    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard !model.isViewerPresented else { return .ignored }
        // While the search field is focused, defer every key to it so typing —
        // and native text editing like ⌘A (select all text) — isn't hijacked
        // by the list's shortcuts.
        guard !searchFocused else { return .ignored }

        if press.modifiers.contains(.command), press.key == KeyEquivalent("a") {
            model.selectAll()
            return .handled
        }

        // Note: ⌘⌫ "Move to Trash" is handled by the menu-bar command (see
        // LoupeApp), which AppKit routes to the key window through the
        // responder chain. We intentionally don't handle it here so there's a
        // single, unambiguous owner of the shortcut.

        if press.modifiers.isEmpty, press.key == KeyEquivalent("f") {
            model.toggleFlag()
            return .handled
        }

        // Y (no modifiers) opens the tag-input overlay for the selection,
        // handled here so it works regardless of focus / selection count.
        if press.modifiers.isEmpty, press.key == KeyEquivalent("y") {
            model.beginTagging()
            return .handled
        }

        let direction: BrowserModel.MoveDirection
        switch press.key {
        case .upArrow:   direction = .up
        case .downArrow: direction = .down
        default:         return .ignored
        }

        model.selectFirstIfNeeded()
        let extend = press.modifiers.contains(.shift)
        // A list is a single column, so Up/Down step one row.
        model.moveSelection(direction, columns: 1, extend: extend)
        return .handled
    }

    /// A single list row with all its selection, drag, and context-menu wiring.
    /// Shared by the flat and grouped layouts so both behave identically.
    @ViewBuilder
    private func row(for item: MediaItem) -> some View {
        ListRowView(
            item: item,
            thumbSize: thumbSize,
            showsThumbnail: showsThumbnail,
            verticalPadding: rowVerticalPadding,
            isSelected: model.selectedItems.contains(item.id),
            isFlagged: model.isFlagged(item.id),
            isHidden: model.isHidden(item.id),
            colorTag: model.colorTag(item.id),
            aiCategory: model.aiCategory(item.id),
            textTags: model.textTags(item.id),
            method: model.thumbnailMethod,
            videoPosition: model.videoThumbnailPosition
        )
        .id(item.id)
        .contentShape(Rectangle())
        .onClick(
            single: { mods in
                suppressNextScroll = true
                if mods.command {
                    model.toggleSelection(item.id)
                } else if mods.shift {
                    model.extendSelection(to: item.id)
                } else {
                    model.selectOnly(item.id)
                }
                // Only assert focus on an actual transition. Re-setting it true
                // when the list already holds focus made SwiftUI re-run the
                // focusable's "scroll first responder into view" reveal on every
                // click, nudging the scroll position. Guarding the write keeps a
                // click from moving the list.
                if !listFocused { listFocused = true }
            },
            double: { _ in
                suppressNextScroll = true
                if !model.selectedItems.contains(item.id) {
                    model.selectOnly(item.id)
                }
                model.openSelection()
            },
            dragURLs: { dragURLs(for: item) },
            isSelected: { model.selectedItems.contains(item.id) }
        )
        .contextMenu {
            // The fullscreen viewer overlays the grid; right-click there flags the
            // item, so the menu underneath must stay empty (no menu shown).
            if !model.isViewerPresented { contextMenu(for: item) }
        }
    }

    /// A pinned section header for the grouped list layout. Clicking it
    /// collapses or expands the section; a leading chevron shows the state.
    @ViewBuilder
    private func sectionHeader(_ group: BrowserModel.CategoryGroup) -> some View {
        let collapsed = model.isGroupCollapsed(group.id)
        Button {
            model.toggleGroupCollapsed(group.id)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                Image(systemName: group.symbol)
                    .foregroundStyle(.secondary)
                Text(group.title)
                    .font(.headline)
                    .foregroundStyle(group.isResidual ? .secondary : .primary)
                Text("\(group.items.count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background(.bar)
        }
        .buttonStyle(.plain)
        .help(collapsed ? "Expand group" : "Collapse group")
    }

    @ViewBuilder
    private func contextMenu(for item: MediaItem) -> some View {
        let count = model.actionURLs(preferring: item).count
        let suffix = count > 1 ? " (\(count) items)" : ""

        Button("Open in Viewer") {
            if !model.selectedItems.contains(item.id) { model.selectOnly(item.id) }
            model.isViewerPresented = true
        }

        Divider()

        let targetsFlagged = flagStateForMenu(item)
        Button(flagMenuTitle(targetsFlagged, suffix: suffix),
               systemImage: targetsFlagged == .allFlagged ? "flag.slash" : "flag") {
            model.toggleFlag(item)
        }

        let targetsHidden = hiddenStateForMenu(item)
        Button(targetsHidden ? "Unhide\(suffix)" : "Hide\(suffix)",
               systemImage: targetsHidden ? "eye" : "eye.slash") {
            model.toggleHidden(item)
        }

        colorTagMenu(for: item, suffix: suffix)

        if classifyTargetCount(for: item) > 0 {
            Button("Classify with AI\(suffix)", systemImage: "sparkles") {
                model.classifySelection(item)
            }
            .disabled(model.isClassifying)
            Button("Find Faces\(suffix)", systemImage: "person.crop.circle") {
                model.recognizeFacesInSelection(item)
            }
            .disabled(model.isClassifying)

            // Manual corrections: move file(s) between categories/people.
            ClassificationEditMenu(model: model, item: item)
        }

        Divider()

        Button("Copy\(suffix)", systemImage: "doc.on.doc") {
            model.copyToClipboard(item)
        }
        // Export the picture(s) to a chosen folder, re-encoded at a picked
        // resolution and format (optionally without EXIF). Only offered when
        // the target(s) include an image.
        if model.imageURLs(preferring: item).isEmpty == false {
            Menu("Export Image As") {
                Picker("Format", selection: $model.exportFormat) {
                    ForEach(ImageCopyFormat.allCases, id: \.self) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .pickerStyle(.inline)
                Picker("Resolution", selection: $model.exportScale) {
                    ForEach(ImageCopyScale.allCases, id: \.self) { scale in
                        Text(scale.displayName).tag(scale)
                    }
                }
                .pickerStyle(.inline)
                if model.exportFormat == .jpeg {
                    Picker("Quality", selection: $model.exportJPEGQuality) {
                        ForEach(LoupeCommands.jpegQualityPresets, id: \.self) { q in
                            Text("\(q)").tag(q)
                        }
                    }
                    .pickerStyle(.inline)
                }
                Toggle("Remove EXIF / Metadata", isOn: $model.exportStripsMetadata)
                    .disabled(!model.exportFormat.canCarryMetadata)
                Divider()
                Button("Export to Folder…") {
                    model.exportImagesToChosenFolder(item)
                }
            }
            .disabled(model.isExportingImages)
        }
        Button("Open with Default App\(suffix)") {
            model.openInDefaultApp(item)
        }
        Button("Open in New Window\(suffix)") {
            model.openInNewWindow(item)
        }
        Button("Open in New Window\(suffix)") {
            model.openInNewWindow(item)
        }
        Button("Reveal in Finder\(suffix)") {
            model.revealInFinder(item)
        }

        Divider()

        Button("Move to Trash\(suffix)", systemImage: "trash", role: .destructive) {
            Task { await model.moveToTrash(item) }
        }
        // No .keyboardShortcut here: a shortcut on a context-menu button is
        // registered globally for every row while the list is visible, so many
        // buttons would claim ⌘⌫ at once and fight the single global handler in
        // ContentView — the cause of the key working only sometimes. The global
        // hotkey covers ⌘⌫; the menu still shows it as a hint.
    }

    /// How many image items a classify action would act on for `item`: the
    /// image(s) in the selection when the clicked row is part of it, else just
    /// the clicked row if it's an image. Zero hides the menu entry.
    private func classifyTargetCount(for item: MediaItem) -> Int {
        if model.selectedItems.contains(item.id) {
            return model.selectedMediaItems.filter { $0.kind == .image }.count
        }
        return item.kind == .image ? 1 : 0
    }

    private enum FlagState { case allFlagged, someOrNone }

    private func flagStateForMenu(_ item: MediaItem) -> FlagState {
        let targets: [MediaItem.ID]
        if model.selectedItems.contains(item.id) {
            targets = Array(model.selectedItems)
        } else {
            targets = [item.id]
        }
        let allFlagged = !targets.isEmpty && targets.allSatisfy { model.isFlagged($0) }
        return allFlagged ? .allFlagged : .someOrNone
    }

    private func flagMenuTitle(_ state: FlagState, suffix: String) -> String {
        state == .allFlagged ? "Unflag\(suffix)" : "Flag for Later\(suffix)"
    }

    /// Whether every target of a hide action is already hidden, to choose
    /// between "Hide" and "Unhide" in the menu.
    private func hiddenStateForMenu(_ item: MediaItem) -> Bool {
        let targets: [MediaItem.ID]
        if model.selectedItems.contains(item.id) {
            targets = Array(model.selectedItems)
        } else {
            targets = [item.id]
        }
        return !targets.isEmpty && targets.allSatisfy { model.isHidden($0) }
    }

    /// Right-click "Color Tag" submenu, mirroring the grid's.
    @ViewBuilder
    private func colorTagMenu(for item: MediaItem, suffix: String) -> some View {
        Menu("Color Tag\(suffix)") {
            ForEach(ColorTag.allInHotkeyOrder, id: \.self) { tag in
                Button(tag.displayName, systemImage: tag.symbol) {
                    model.toggleColorTag(tag, item: item)
                }
            }
            Divider()
            Button("Remove Tag") { model.clearColorTag(item: item) }
        }
    }
}

/// Fixed metrics shared by the list header and its rows so columns line up.
enum ListRowMetrics {
    /// Narrowest the name column may get before other columns are dropped.
    static let minNameWidth: CGFloat = 200
    static let columnSpacing: CGFloat = 12
    static let typeWidth: CGFloat = 180
    static let dateWidth: CGFloat = 140
    static let sizeWidth: CGFloat = 80
}

/// Optional list columns, hidden least-relevant first when the list is narrow.
struct ListColumns: OptionSet {
    let rawValue: Int
    static let size = ListColumns(rawValue: 1)
    static let modified = ListColumns(rawValue: 2)
    static let created = ListColumns(rawValue: 4)
    static let type = ListColumns(rawValue: 8)
    static let all: ListColumns = [.size, .modified, .created, .type]

    /// Keeps columns in priority order (size, modified, created, type) while
    /// the name column still gets at least `minNameWidth`.
    static func visible(width: CGFloat, thumbSize: CGFloat) -> ListColumns {
        let spacing = ListRowMetrics.columnSpacing
        var remaining = width - 24 - thumbSize - spacing - ListRowMetrics.minNameWidth
        var result: ListColumns = []
        let ordered: [(ListColumns, CGFloat)] = [
            (.size, ListRowMetrics.sizeWidth),
            (.modified, ListRowMetrics.dateWidth),
            (.created, ListRowMetrics.dateWidth),
            (.type, ListRowMetrics.typeWidth),
        ]
        for (column, w) in ordered {
            guard remaining >= w + spacing else { break }
            remaining -= w + spacing
            result.insert(column)
        }
        return result
    }
}

private struct ListColumnsKey: EnvironmentKey {
    static let defaultValue: ListColumns = .all
}
extension EnvironmentValues {
    var listColumns: ListColumns {
        get { self[ListColumnsKey.self] }
        set { self[ListColumnsKey.self] = newValue }
    }
}

/// A single file row: small thumbnail, filename, creation & modification dates,
/// and size.
private struct ListRowView: View {
    @Environment(\.listColumns) private var columns
    let item: MediaItem
    let thumbSize: Double
    /// When false (smallest row size), show a file-type icon instead of a
    /// generated thumbnail and skip thumbnail loading entirely.
    var showsThumbnail: Bool = true
    let verticalPadding: Double
    let isSelected: Bool
    var isFlagged: Bool = false
    /// Whether this item is hidden (shows an eye.slash badge). Only visible in
    /// the "Hidden" Library view.
    var isHidden: Bool = false
    var colorTag: ColorTag? = nil
    /// AI-assigned category, if classified. Shown as a small pill after the name.
    var aiCategory: String? = nil
    /// Free-text tags assigned to the item. Shown as small blue pills after the
    /// name, like the AI-category pill.
    var textTags: [String] = []
    /// The window's active thumbnail-generation method.
    var method: ThumbnailMethod = .hybrid
    /// Where in a video its thumbnail frame is taken (the window's setting).
    var videoPosition: VideoThumbnailPosition = .defaultPosition

    @State private var image: NSImage?
    /// Codec + pixel dimensions, probed lazily for video and image rows.
    @State private var metadata: MediaMetadata = .empty

    /// Uppercased file extension shown as the file type (e.g. "MP4", "PNG").
    private var fileType: String {
        item.url.pathExtension.uppercased()
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    private static let byteFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f
    }()

    var body: some View {
        HStack(spacing: ListRowMetrics.columnSpacing) {
            thumbnail
                .frame(width: thumbSize, height: thumbSize)
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 2) {
                        if isHidden {
                            Image(systemName: "eye.slash.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .padding(2)
                                .background(Color.secondary, in: Circle())
                        }
                        if isFlagged {
                            Image(systemName: "flag.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.white)
                                .padding(2)
                                .background(Color.orange, in: Circle())
                        }
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let colorTag {
                        Circle()
                            .fill(colorTag.color)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(.white, lineWidth: 1))
                            .padding(2)
                            .help("\(colorTag.displayName) tag")
                    }
                }

            HStack(spacing: 6) {
                Text(item.name)
                    .lineLimit(1)
                    .truncationMode(.middle)

                // Free-text tags as small blue pills, each with the tag icon.
                ForEach(textTags, id: \.self) { tag in
                    Label(tag, systemImage: "tag.fill")
                        .font(.caption2)
                        .lineLimit(1)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.85), in: Capsule())
                        .help("Tag: \(tag)")
                }

                if let aiCategory {
                    Label(aiCategory, systemImage: "sparkles")
                        .font(.caption2)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                        .help("AI category: \(aiCategory)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if columns.contains(.type) {
                typeColumn
                    .frame(width: ListRowMetrics.typeWidth, alignment: .leading)
            }
            if columns.contains(.created) {
                Text(dateString(item.creationDate))
                    .frame(width: ListRowMetrics.dateWidth, alignment: .leading)
                    .foregroundStyle(.secondary)
            }
            if columns.contains(.modified) {
                Text(dateString(item.modificationDate))
                    .frame(width: ListRowMetrics.dateWidth, alignment: .leading)
                    .foregroundStyle(.secondary)
            }
            if columns.contains(.size) {
                Text(Self.byteFormatter.string(fromByteCount: item.fileSize))
                    .frame(width: ListRowMetrics.sizeWidth, alignment: .trailing)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, verticalPadding)
        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        // Conditionally inserted (not a persistent view whose fill flips to
        // `.clear`) so the selection tint reliably disappears when the
        // selection clears. A persistent fill-switching background could linger
        // on screen after clearing because SwiftUI elides the repaint when only
        // the resolved color changes — the same lazy-container quirk the grid's
        // `ThumbnailView` works around.
        .background {
            if isSelected {
                Color.accentColor.opacity(0.15)
            }
        }
        // Only load a thumbnail when the row actually shows one; at the
        // smallest size we display a file-type icon and skip the work.
        .task(id: showsThumbnail ? "\(method.rawValue)@\(videoPosition.rawValue)@\(item.id.absoluteString)" : nil) {
            await loadThumbnail()
        }
        // Metadata (codec/dimensions) is only probed for video/image rows, and
        // an already-resolved value is read synchronously from the main-actor
        // cache below — so most rows never spawn a task here while scrolling.
        .task(id: metadataNeedsProbe ? item.id : nil) { await probeMetadata() }
        .onChange(of: item.id, initial: true) { _, _ in
            metadata = MediaMetadataCache.cached(for: item.url) ?? .empty
        }
    }

    /// True only for video/image rows whose metadata isn't cached yet, so the
    /// probe task is attached only when there is real work to do.
    private var metadataNeedsProbe: Bool {
        guard item.kind == .video || item.kind == .image else { return false }
        return MediaMetadataCache.cached(for: item.url) == nil
    }

    /// The Type column: the uppercased extension plus, for video and image
    /// files, the codec (video only) and pixel dimensions — all on one line so
    /// every row stays the same height.
    @ViewBuilder
    private var typeColumn: some View {
        Text(typeText)
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(.secondary)
    }

    /// Single-line type text: the extension, then codec (video only) and
    /// dimensions as they resolve, joined by " · ".
    private var typeText: String {
        var parts: [String] = [fileType.isEmpty ? "—" : fileType]
        if item.kind == .video, let codec = metadata.codec {
            parts.append(codec.uppercased())
        }
        if let size = metadata.pixelSize {
            parts.append(size.displayString)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var thumbnail: some View {
        if showsThumbnail {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.12))

                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .antialiased(true)
                        .aspectRatio(contentMode: .fit)
                        .padding(2)
                } else {
                    Image(systemName: item.kind.fallbackSymbol)
                        .font(.system(size: thumbSize * 0.4))
                        .foregroundStyle(.secondary)
                }

                if item.kind == .video {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: thumbSize * 0.32))
                        .foregroundStyle(.white, .black.opacity(0.5))
                }
            }
        } else {
            // Smallest row size: a plain file-type icon, no thumbnail.
            Image(systemName: item.kind.fallbackSymbol)
                .font(.system(size: thumbSize * 0.6))
                .foregroundStyle(.secondary)
        }
    }

    private func dateString(_ date: Date) -> String {
        guard date != .distantPast else { return "—" }
        return Self.dateFormatter.string(from: date)
    }

    private func loadThumbnail() async {
        guard showsThumbnail else { return }
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let target = CGSize(width: thumbSize, height: thumbSize)

        // Retry transient misses, same as the grid cell (see
        // `ThumbnailView.loadThumbnail`): `.cancelled` means a display change
        // cut the request short, so ask again; `.failed` is retried a few times
        // with backoff before we leave the row showing its type icon, so a
        // momentary decode failure in a large folder recovers instead of
        // stranding the row permanently.
        for attempt in 0..<Self.maxLoadAttempts {
            if Task.isCancelled { return }
            let outcome = await ThumbnailProvider.shared.thumbnailOutcome(
                for: item.url, size: target, scale: scale,
                method: method, videoPosition: videoPosition
            )
            switch outcome {
            case .image(let img):
                image = img
                return
            case .cancelled:
                continue
            case .failed:
                if attempt == Self.maxLoadAttempts - 1 { return }
                let delay = Self.retryBaseDelay * UInt64(attempt + 1)
                try? await Task.sleep(nanoseconds: delay)
                if Task.isCancelled { return }
            }
        }
    }

    /// Retry budget for genuine `.failed` results; `.cancelled` rounds don't
    /// count. Matches `ThumbnailView`'s policy so grid and list recover from a
    /// transient miss identically.
    private static let maxLoadAttempts = 4

    /// Base backoff between `.failed` retries, scaled by attempt number.
    private static let retryBaseDelay: UInt64 = 300_000_000

    private func probeMetadata() async {
        guard item.kind == .video || item.kind == .image else { return }
        let result = await VideoMetadataProvider.shared.metadata(for: item.url, kind: item.kind)
        metadata = result
    }
}
