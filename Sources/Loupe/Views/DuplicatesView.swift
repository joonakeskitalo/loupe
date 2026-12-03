import SwiftUI
import AppKit

/// Sheet for finding and removing duplicate files. Shows each group of exact or
/// similar files side by side with the suggested keeper preselected; the user
/// can flip any file between Keep and Remove, then move the marked ones to the
/// Trash (recoverable). A group always keeps at least one file.
struct DuplicatesView: View {
    @Bindable var model: BrowserModel
    /// Files marked for removal.
    @State private var marked: Set<URL> = []
    @State private var confirmTrash = false
    @State private var isTrashing = false
    /// The file shown in the large preview, if any.
    @State private var previewing: PreviewTarget?
    /// The tile the keyboard cursor is on (highlighted; arrow keys move it).
    @State private var cursor: URL?
    /// Transport of the video/audio currently in the preview, for its hotkeys.
    @State private var playback: (any PlaybackController)?
    /// The file the sidebar player is loaded with. Trails `cursor` by a short
    /// delay so holding an arrow key doesn't spin up a player per tile.
    @State private var sidebarURL: URL?
    /// Cached positions and sizes so key handling and the footer total don't
    /// rescan every group.
    @State private var lookup = Lookup()

    private struct Lookup {
        var position: [URL: (group: Int, item: Int)] = [:]
        var sizes: [URL: Int64] = [:]
        var flat: [MediaItem] = []
    }

    private struct PreviewTarget: Equatable {
        let groupID: Int
        let url: URL
    }

    private static let tileSize: CGFloat = 150
    private static let minSidebarWidth: CGFloat = 220
    /// Space always left for the file grid.
    private static let minContentWidth: CGFloat = 340
    /// Preview sidebar width, adjustable by dragging its left edge.
    @AppStorage("duplicatesSidebarWidth") private var sidebarWidth: Double = 320
    /// Width when the current drag began.
    @State private var dragStartWidth: Double?

    private var markedBytes: Int64 {
        marked.reduce(Int64(0)) { $0 + (lookup.sizes[$1] ?? 0) }
    }

    private func rebuildLookup() {
        var next = Lookup()
        for (gi, group) in model.duplicateGroups.enumerated() {
            for (ii, item) in group.items.enumerated() {
                next.position[item.url] = (gi, ii)
                next.sizes[item.url] = item.fileSize
                next.flat.append(item)
            }
        }
        lookup = next
    }

    private func group(containing url: URL) -> DuplicateGroup? {
        let groups = model.duplicateGroups
        if let pos = lookup.position[url], groups.indices.contains(pos.group),
           groups[pos.group].items.contains(where: { $0.url == url }) {
            return groups[pos.group]
        }
        return groups.first { $0.items.contains { $0.url == url } }
    }

    private func item(for url: URL) -> MediaItem? {
        group(containing: url)?.items.first { $0.url == url }
    }

    var body: some View {
        VStack(spacing: 0) {
            // The sheet's own buttons are disabled while previewing so they
            // can't hold focus or show a highlight through the dimmed overlay.
            header.disabled(previewing != nil)
            Divider()
            GeometryReader { geo in
                let maxWidth = max(Self.minSidebarWidth, geo.size.width - Self.minContentWidth)
                let width = min(max(sidebarWidth, Self.minSidebarWidth), maxWidth)
                HStack(spacing: 0) {
                    content
                    sidebarHandle(maxWidth: maxWidth, current: width)
                    previewSidebar
                        .frame(width: width)
                }
            }
            Divider()
            footer.disabled(previewing != nil)
        }
        .frame(minWidth: 760, idealWidth: 960, maxWidth: .infinity,
               minHeight: 520, idealHeight: 680, maxHeight: .infinity)
        .background(ResizableSheet(minSize: CGSize(width: 760, height: 520)))
        .background(KeyCommandMonitor { handleKey($0) })
        .overlay { previewOverlay }
        .onAppear { rebuildLookup(); resetMarks() }
        .onChange(of: model.duplicateRunID) { rebuildLookup(); resetMarks() }
        .task(id: cursor) { await syncSidebar() }
        .onDisappear { model.cancelDuplicateSearch() }
        .confirmationDialog(
            "Move \(marked.count) \(marked.count == 1 ? "file" : "files") to the Trash?",
            isPresented: $confirmTrash,
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) { trashMarked() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Frees \(byteString(markedBytes)). You can restore them from the Trash.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Find Duplicates").font(.headline)
                Text(scopeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.hasSearchedDuplicates {
                // Changing the match type re-runs the search straight away
                // (restarting any search already in progress).
                Picker("Match", selection: $model.duplicateSensitivity) {
                    ForEach(DuplicateSensitivity.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(width: 260)
                .onChange(of: model.duplicateSensitivity) { model.findDuplicates() }
            }
        }
        .padding(10)
    }

    /// Draggable divider between the grid and the preview sidebar.
    private func sidebarHandle(maxWidth: CGFloat, current: CGFloat) -> some View {
        Divider()
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = dragStartWidth ?? Double(current)
                                dragStartWidth = start
                                let proposed = start - Double(value.translation.width)
                                sidebarWidth = min(max(proposed, Double(Self.minSidebarWidth)),
                                                   Double(maxWidth))
                            }
                            .onEnded { _ in dragStartWidth = nil }
                    )
            }
            .accessibilityHidden(true)
    }

    private var scopeText: String {
        let started = model.hasSearchedDuplicates || model.isFindingDuplicates
        let n = started ? model.duplicateScanCount : model.duplicateSearchItems.count
        let files = "\(n) \(n == 1 ? "file" : "files")"
        if started { return "Searched \(files)" }
        return model.duplicateSearchIsSelection ? "\(files) selected" : "\(files) in the current view"
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if model.isFindingDuplicates {
            VStack(spacing: 10) {
                ProgressView(
                    value: Double(model.duplicateProgress),
                    total: Double(max(model.duplicateTotal, 1))
                )
                .frame(width: 280)
                Text("Comparing files… \(model.duplicateProgress) of \(model.duplicateTotal)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Cancel") { model.cancelDuplicateSearch() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.hasSearchedDuplicates {
            placeholder("Select at least two files to compare.")
        } else if model.duplicateGroups.isEmpty {
            placeholder("No duplicates found.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(model.duplicateGroups) { group in
                            groupView(group)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: cursor) {
                    if let cursor { proxy.scrollTo(cursor, anchor: .center) }
                }
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupView(_ group: DuplicateGroup) -> some View {
        let keptCount = group.items.reduce(0) { $0 + (marked.contains($1.url) ? 0 : 1) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(
                    group.kind == .exact ? "Exact copies" : "Similar \(group.similarNoun)",
                    systemImage: group.kind == .exact ? "equal.circle" : "square.on.square"
                )
                .font(.subheadline.weight(.semibold))
                Text("\(group.items.count) files · \(byteString(group.reclaimableBytes)) reclaimable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(group.items) { item in
                        let isMarked = marked.contains(item.url)
                        DuplicateTile(
                            item: item,
                            detail: detail(for: item, in: group),
                            size: Self.tileSize,
                            isMarked: isMarked,
                            isCursor: cursor == item.url,
                            isSoleKeeper: !isMarked && keptCount == 1,
                            onSelect: { cursor = item.url },
                            onToggle: { cursor = item.url; toggle(item.url) },
                            onPreview: {
                                cursor = item.url
                                previewing = PreviewTarget(groupID: group.id, url: item.url)
                            },
                            onKeepOnly: { cursor = item.url; keepOnly(item.url) }
                        )
                        .equatable()
                        .id(item.url)
                    }
                }
                .padding(.bottom, 4)
            }
        }
    }

    private func detail(for item: MediaItem, in group: DuplicateGroup) -> String {
        var parts: [String] = []
        if let size = group.pixelSizes[item.url] {
            parts.append("\(Int(size.width))×\(Int(size.height))")
        }
        parts.append(byteString(item.fileSize))
        return parts.joined(separator: " · ")
    }

    // MARK: Preview sidebar

    /// Live preview of the tile the cursor is on. Clicking a tile (or moving
    /// with the arrow keys) selects it here; the checkbox only toggles removal.
    @ViewBuilder
    private var previewSidebar: some View {
        VStack(spacing: 0) {
            Text("Preview")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            Divider()
            if let (group, item) = cursorItem() {
                Group {
                    if previewing != nil {
                        // The modal preview owns playback; avoid two players.
                        sidebarPlaceholder("Previewing…", symbol: "eye")
                    } else if let url = sidebarURL, let shown = self.item(for: url) {
                        SidebarPreview(url: shown.url, kind: shown.kind)
                            .id(shown.url)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                HStack {
                    let isMarked = marked.contains(item.url)
                    Button(isMarked ? "Keep" : "Remove") { toggle(item.url) }
                        .help("Flip this file between keep and remove (Space)")
                    Button("Keep Only This") { keepOnly(item.url) }
                        .help("Keep this file and mark every other file in its group for removal (K)")
                }
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.caption.weight(.semibold))
                        .lineLimit(2).truncationMode(.middle)
                    Text(detail(for: item, in: group))
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(item.url.deletingLastPathComponent().path)
                        .font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(2).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding(10)
            } else {
                sidebarPlaceholder("Select a file to preview", symbol: "sidebar.squares.right")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func sidebarPlaceholder(_ text: String, symbol: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.largeTitle).foregroundStyle(.tertiary)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Preview

    @ViewBuilder
    private var previewOverlay: some View {
        if let target = previewing,
           let group = model.duplicateGroups.first(where: { $0.id == target.groupID }),
           let index = group.items.firstIndex(where: { $0.url == target.url }) {
            let item = group.items[index]
            let isMarked = marked.contains(item.url)
            ZStack {
                Color.black.opacity(0.45)
                    .onTapGesture { previewing = nil }
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).font(.headline).lineLimit(1)
                            Text("\(detail(for: item, in: group)) · \(item.url.deletingLastPathComponent().path)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Text("\(index + 1) of \(group.items.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    Divider()
                    Group {
                        switch item.kind {
                        case .video, .audio:
                            // Quick Look's embedded player doesn't play inside
                            // a sheet, so use the app's own player (AVFoundation
                            // or mpv for mkv/webm), same as the main preview.
                            VideoPlayerView(url: item.url) { controller in
                                playback = controller
                            }
                        default:
                            QuickLookView(url: item.url)
                        }
                    }
                    .id(item.url)
                    .background { videoHotkeys(for: item) }
                    Divider()
                    HStack {
                        Button("Previous", systemImage: "chevron.left") {
                            step(-1, in: group, from: index)
                        }
                        .disabled(group.items.count < 2)
                        Button("Next", systemImage: "chevron.right") {
                            step(1, in: group, from: index)
                        }
                        .disabled(group.items.count < 2)
                        Spacer()
                        Button("Keep Only This") { keepOnly(item.url) }
                        Button(isMarked ? "Keep This File" : "Mark for Removal") {
                            toggle(item.url)
                        }
                        Button("Close") { previewing = nil }
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding(10)
                }
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.3)))
                .padding(28)
            }
            .accessibilityAddTraits(.isModal)
        }
    }

    /// Fullscreen-viewer playback keys for a video/audio preview: 0–9 jump to
    /// 0–90% of the duration, K/Space play-pause, U/O skip ∓/±15 s (⇧ = 60 s),
    /// and , / . step a frame. ←/→ keep stepping between files.
    @ViewBuilder
    private func videoHotkeys(for item: MediaItem) -> some View {
        if item.kind == .video || item.kind == .audio {
            ZStack {
                ForEach(0..<10, id: \.self) { digit in
                    hotkey(KeyEquivalent(Character("\(digit)")), []) {
                        playback?.seek(toFraction: Double(digit) / 10.0)
                    }
                }
                hotkey("k", []) { playback?.togglePlay() }
                hotkey(.space, []) { playback?.togglePlay() }
                hotkey("u", []) { playback?.skip(by: -15) }
                hotkey("o", []) { playback?.skip(by: 15) }
                hotkey("u", .shift) { playback?.skip(by: -60) }
                hotkey("o", .shift) { playback?.skip(by: 60) }
                hotkey(",", []) { playback?.stepFrame(by: -1) }
                hotkey(".", []) { playback?.stepFrame(by: 1) }
            }
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
    }

    /// An invisible button that only exists to carry a key equivalent.
    private func hotkey(_ key: KeyEquivalent, _ modifiers: EventModifiers,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) { EmptyView() }
            .keyboardShortcut(key, modifiers: modifiers)
            .focusable(false)
    }

    /// Moves the preview to the neighboring file in the group, wrapping around.
    private func step(_ delta: Int, in group: DuplicateGroup, from index: Int) {
        let count = group.items.count
        guard count > 1 else { return }
        let next = (index + delta + count) % count
        let url = group.items[next].url
        cursor = url
        previewing = PreviewTarget(groupID: group.id, url: url)
    }

    // MARK: Keyboard

    /// Handles a key from the window-level monitor; returns true if consumed.
    /// Grid: arrows move the cursor (←/→ through the files in order, ↑/↓ between
    /// groups), Space / Return toggle Keep/Remove, K keeps only the cursor file in its group (double-click opens the preview). Preview: ←/→ step
    /// through the group's files, Return toggles Keep/Remove.
    private func handleKey(_ code: UInt16) -> Bool {
        guard !confirmTrash, !model.isFindingDuplicates else { return false }
        let groups = model.duplicateGroups
        guard !groups.isEmpty else { return false }

        if let target = previewing {
            guard let group = groups.first(where: { $0.id == target.groupID }),
                  let index = group.items.firstIndex(where: { $0.url == target.url })
            else { return false }
            switch code {
            case 123: step(-1, in: group, from: index); return true
            case 124: step(1, in: group, from: index); return true
            case 36, 76: toggle(group.items[index].url); return true
            case 40: keepOnly(group.items[index].url); return true
            default: return false
            }
        }

        switch code {
        case 123, 124, 125, 126:
            moveCursor(code, in: groups)
            return true
        case 49, 36, 76:
            guard let cursor else { return false }
            toggle(cursor)
            return true
        case 40:
            guard let cursor else { return false }
            keepOnly(cursor)
            return true
        default:
            return false
        }
    }

    private func cursorItem() -> (DuplicateGroup, MediaItem)? {
        guard let cursor, let group = group(containing: cursor),
              let item = group.items.first(where: { $0.url == cursor })
        else { return nil }
        return (group, item)
    }

    private func moveCursor(_ code: UInt16, in groups: [DuplicateGroup]) {
        guard let current = cursor, let pos = lookup.position[current],
              groups.indices.contains(pos.group)
        else {
            cursor = groups.first?.items.first?.url
            return
        }
        switch code {
        case 123, 124:
            // Walk the files in display order, crossing group boundaries.
            guard let flatIndex = lookup.flat.firstIndex(where: { $0.url == current }) else {
                cursor = groups.first?.items.first?.url
                return
            }
            let next = min(max(flatIndex + (code == 124 ? 1 : -1), 0), lookup.flat.count - 1)
            cursor = lookup.flat[next].url
        default:
            let target = pos.group + (code == 125 ? 1 : -1)
            guard groups.indices.contains(target) else { return }
            let items = groups[target].items
            cursor = items[min(pos.item, items.count - 1)].url
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            Text(marked.isEmpty
                 ? "Nothing marked for removal"
                 : "\(marked.count) marked · \(byteString(markedBytes))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Reset Suggestions") { resetMarks() }
                .disabled(model.duplicateGroups.isEmpty)
            Button("Done") { model.showDuplicatesPanel = false }
                // Esc closes the preview first, so Done only owns it otherwise.
                .keyboardShortcut(previewing == nil ? .cancelAction : nil)
            Button("Move \(marked.count) to Trash…", role: .destructive) { confirmTrash = true }
                .disabled(marked.isEmpty || isTrashing || model.isFindingDuplicates)
        }
        .padding(10)
    }

    // MARK: Actions

    /// Marks everything except each group's suggested keeper.
    private func resetMarks() {
        cursor = model.duplicateGroups.first?.items.first?.url
        marked = Set(model.duplicateGroups.flatMap { $0.items.dropFirst().map(\.url) })
    }

    /// Flips a file between keep and remove, but never marks a group's last
    /// remaining kept file.
    private func toggle(_ url: URL) {
        if marked.contains(url) {
            marked.remove(url)
        } else {
            guard let group = group(containing: url) else { return }
            let keptCount = group.items.filter { !marked.contains($0.url) }.count
            guard keptCount > 1 else { return }
            marked.insert(url)
        }
    }

    /// Keeps `url` and marks every other file in its group for removal.
    private func keepOnly(_ url: URL) {
        guard let group = group(containing: url) else { return }
        for other in group.items {
            if other.url == url { marked.remove(other.url) } else { marked.insert(other.url) }
        }
    }

    /// Loads the sidebar player for the cursor tile once it has settled.
    private func syncSidebar() async {
        guard let target = cursor else { sidebarURL = nil; return }
        if sidebarURL != nil {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        sidebarURL = target
    }

    private func trashMarked() {
        let urls = Array(marked)
        isTrashing = true
        Task {
            await model.trashDuplicates(urls)
            // Remaining marks are the ones that failed to trash; drop any whose
            // file is gone so the count stays honest.
            rebuildLookup()
            let present = Set(lookup.sizes.keys)
            marked.formIntersection(present)
            if let target = previewing, !present.contains(target.url) { previewing = nil }
            if let c = cursor, !present.contains(c) { cursor = model.duplicateGroups.first?.items.first?.url }
            isTrashing = false
        }
    }

    private func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// The sidebar's live preview. A separate value view so SwiftUI skips it when
/// only marks or the cursor highlight change.
private struct SidebarPreview: View {
    let url: URL
    let kind: MediaKind

    var body: some View {
        switch kind {
        case .video, .audio: VideoPlayerView(url: url)
        default: QuickLookView(url: url)
        }
    }
}

/// One file in a duplicate group. Compared by value (closures excluded) so a
/// mark or cursor change only re-renders the tiles whose state changed.
private struct DuplicateTile: View, Equatable {
    let item: MediaItem
    let detail: String
    let size: CGFloat
    let isMarked: Bool
    let isCursor: Bool
    /// True when this is the only file left to keep in its group.
    let isSoleKeeper: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    let onPreview: () -> Void
    let onKeepOnly: () -> Void

    nonisolated static func == (l: Self, r: Self) -> Bool {
        l.item == r.item && l.detail == r.detail && l.size == r.size
            && l.isMarked == r.isMarked && l.isCursor == r.isCursor
            && l.isSoleKeeper == r.isSoleKeeper
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack(alignment: .topLeading) {
                DuplicateThumbnail(item: item, size: size)
                    .frame(width: size, height: size)
                    .background(Color.secondary.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .opacity(isMarked ? 0.45 : 1)
                // Instant single/double click (SwiftUI's competing tap
                // gestures delay the single click).
                ClickCatcher(onSingle: { _ in onSelect() }, onDouble: { _ in onPreview() })
                    .frame(width: size, height: size)
                Text(isMarked ? "Remove" : "Keep")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(isMarked ? Color.red : Color.green, in: Capsule())
                    .foregroundStyle(.white)
                    .padding(6)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Toggle(isOn: Binding(get: { isMarked }, set: { _ in onToggle() })) {
                    Text("Mark \(item.name) for removal")
                }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .help(isMarked ? "Keep this file" : "Mark for removal")
                .padding(6)
                .frame(width: size, height: size, alignment: .topTrailing)
                Button(action: onKeepOnly) {
                    Image(systemName: "star.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .green.opacity(isSoleKeeper ? 0.4 : 0.85))
                }
                .buttonStyle(.plain)
                .disabled(isSoleKeeper)
                .help("Keep only this file, remove the others in the group (K)")
                .accessibilityLabel("Keep only \(item.name)")
                .padding(6)
                .frame(width: size, height: size, alignment: .bottomLeading)
                Button(action: onPreview) {
                    Image(systemName: "eye.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.55))
                }
                .buttonStyle(.plain)
                .help("Preview")
                .accessibilityLabel("Preview \(item.name)")
                .padding(6)
                .frame(width: size, height: size, alignment: .bottomTrailing)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isMarked ? Color.red.opacity(0.7) : Color.green.opacity(0.7), lineWidth: 2)
                    .allowsHitTesting(false)
            )
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.caption).lineLimit(1)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(item.parentDirectory.lastPathComponent)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(ClickCatcher(onSingle: { _ in onSelect() }, onDouble: { _ in onPreview() }))
        }
        .frame(width: size)
        .padding(4)
        .background(
            isCursor ? Color.accentColor.opacity(0.2) : Color.clear,
            in: RoundedRectangle(cornerRadius: 9))
        .contextMenu {
            Button("Preview", action: onPreview)
            Button("Keep Only This One", action: onKeepOnly)
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
        .help(item.url.path)
    }
}

/// A square thumbnail loaded through the shared provider.
private struct DuplicateThumbnail: View {
    let item: MediaItem
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        // A tile recreated after scrolling away paints from the cache on its
        // first frame instead of flashing the fallback icon.
        let shown = image ?? ThumbnailProvider.shared.cachedThumbnail(for: item.url)
        return Group {
            if let image = shown {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: item.kind.fallbackSymbol)
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: item.url) {
            image = await ThumbnailProvider.shared.thumbnail(
                for: item.url,
                size: CGSize(width: size, height: size),
                scale: NSScreen.main?.backingScaleFactor ?? 2
            )
        }
        .accessibilityHidden(true)
    }
}

/// Makes the hosting sheet window user-resizable (SwiftUI sheets are fixed-size
/// on macOS by default) and remembers the size the user chose between opens.
private struct ResizableSheet: NSViewRepresentable {
    let minSize: CGSize

    func makeNSView(context: Context) -> ResizableSheetView {
        let view = ResizableSheetView()
        view.minSize = minSize
        return view
    }

    func updateNSView(_ nsView: ResizableSheetView, context: Context) {}
}

private final class ResizableSheetView: NSView {
    var minSize = CGSize(width: 760, height: 520)
    private static let sizeKey = "duplicatesSheetSize"

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.styleMask.insert(.resizable)
        window.contentMinSize = minSize

        // Apply the remembered size after SwiftUI's initial layout pass.
        if let saved = UserDefaults.standard.string(forKey: Self.sizeKey) {
            let size = NSSizeFromString(saved)
            if size.width >= minSize.width, size.height >= minSize.height {
                DispatchQueue.main.async { [weak window] in window?.setContentSize(size) }
            }
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(didEndLiveResize(_:)),
            name: NSWindow.didEndLiveResizeNotification, object: window)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { NotificationCenter.default.removeObserver(self) }
        super.viewWillMove(toWindow: newWindow)
    }

    @objc private func didEndLiveResize(_ note: Notification) {
        guard let size = window?.contentView?.frame.size else { return }
        UserDefaults.standard.set(NSStringFromSize(size), forKey: Self.sizeKey)
    }
}

/// Window-level key monitor for the duplicates sheet. SwiftUI shortcuts stop
/// firing once a Quick Look or video view takes first responder, so arrow keys
/// are caught here, before the responder chain. The handler returns true to
/// consume a key. Ignores modified keys and text editing.
private struct KeyCommandMonitor: NSViewRepresentable {
    let handler: (UInt16) -> Bool

    func makeNSView(context: Context) -> KeyCommandMonitorView {
        let view = KeyCommandMonitorView()
        view.handler = handler
        return view
    }

    func updateNSView(_ nsView: KeyCommandMonitorView, context: Context) {
        nsView.handler = handler
    }
}

@MainActor
private final class KeyCommandMonitorView: NSView {
    var handler: ((UInt16) -> Bool)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode
            let modified = !event.modifierFlags
                .intersection([.command, .control, .option, .shift]).isEmpty
            let consumed = MainActor.assumeIsolated {
                self?.consume(keyCode: code, modified: modified) ?? false
            }
            return consumed ? nil : event
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func consume(keyCode: UInt16, modified: Bool) -> Bool {
        guard !modified, let window, window.isKeyWindow,
              !(window.firstResponder is NSText)
        else { return false }
        return handler?(keyCode) ?? false
    }
}

/// "Match Type" submenu for the duplicate finder. Choosing a type only sets the
/// strictness; the search itself starts from "Find Duplicates…".
struct DuplicateMatchMenu: View {
    @Bindable var model: BrowserModel

    var body: some View {
        Menu("Match Type", systemImage: "slider.horizontal.3") {
            Picker("Match Type", selection: $model.duplicateSensitivity) {
                ForEach(DuplicateSensitivity.allCases) { sensitivity in
                    Text(sensitivity.rawValue).tag(sensitivity)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .help(model.duplicateSensitivity.summary)
    }
}
