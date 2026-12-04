import SwiftUI

/// A right-hand sidebar showing information and metadata about the current
/// selection. For a single selected item it lists its name, kind, size, pixel
/// dimensions (and video codec), dates, color tag / flag status, and full
/// path. For a multi-selection it summarizes the count and combined size.
///
/// Pixel dimensions / codec come from the same lazy metadata pipeline the list
/// view uses (`MediaMetadataCache` for an already-resolved value, falling back
/// to a `VideoMetadataProvider` probe), so opening the sidebar on an image or
/// video resolves its dimensions without decoding pixels.
struct ItemInfoSidebar: View {
    @Bindable var model: BrowserModel
    /// Upper bound on the rendered width imposed by the window size, so the
    /// sidebar never pushes past the window's edge when the window is small.
    var widthCap: CGFloat = .infinity

    /// The live width while a resize drag is in flight, driven off local state
    /// (not the model) so dragging avoids the model's per-tick `UserDefaults`
    /// write and the observation churn that would re-render the whole sidebar
    /// on every delta. The committed width lands on the model only on drag end.
    @State private var dragWidth: Double?

    /// Width captured when a resize drag begins, so the delta is applied
    /// against a stable base rather than accumulating rounding error.
    @State private var dragStartWidth: Double?
    @State private var handleHovered = false

    /// The width the panel should render at right now.
    private var effectiveWidth: Double { dragWidth ?? model.infoSidebarWidth }

    var body: some View {
        HStack(spacing: 0) {
            resizeHandle
            panel
        }
        .frame(width: min(CGFloat(effectiveWidth), widthCap))
    }

    private var panel: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxHeight: .infinity)
            // The transcode queue is pinned to the bottom, independent of the
            // current selection, so switching videos never misattributes an
            // in-flight export. Shown only while the queue has entries.
            if !model.videoExportQueue.isEmpty {
                Divider()
                VideoExportQueueView(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.bar)
    }

    /// A thin, draggable strip on the sidebar's leading edge. Dragging it left
    /// grows the sidebar, right shrinks it; the model clamps the result to its
    /// min/max. Mirrors the preview sidebar's handle.
    private var resizeHandle: some View {
        Divider()
            .frame(width: 8)
            .overlay(alignment: .center) {
                Capsule()
                    .fill(Color.secondary.opacity(0.35))
                    .frame(width: 2, height: 26)
            }
            .background(.bar)
            // One AppKit view owns the cursor, hover and drag so the cursor and
            // highlight always cover the same area (shared with the preview
            // sidebar).
            .overlay {
                ZStack {
                    Rectangle()
                        .fill(handleHovered || dragWidth != nil ? Color.accentColor.opacity(0.25) : Color.clear)
                    ResizeHitArea(
                        onHover: { handleHovered = $0 },
                        onBegan: { dragStartWidth = model.infoSidebarWidth },
                        onChanged: { delta in
                            // Moving left widens the trailing-pinned panel.
                            let base = dragStartWidth ?? model.infoSidebarWidth
                            dragWidth = min(max(base + Double(delta), BrowserModel.minInfoSidebarWidth),
                                            BrowserModel.maxInfoSidebarWidth)
                        },
                        onEnded: {
                            if let dragWidth { model.infoSidebarWidth = dragWidth }
                            dragWidth = nil
                            dragStartWidth = nil
                        }
                    )
                }
                .frame(width: 4)
            }
            .zIndex(1)
    }

    @ViewBuilder
    private var header: some View {
        HStack {
            Text("Info")
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var content: some View {
        let selected = model.selectedMediaItems
        if selected.count > 1 {
            multiSelection(selected)
        } else if let item = model.primarySelectedItem {
            SingleItemInfo(model: model, item: item)
        } else {
            emptyState
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "sidebar.right")
                .font(.largeTitle)
                .foregroundStyle(.tertiary)
            Text("No selection")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func multiSelection(_ items: [MediaItem]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                thumbnailStack(items)

                InfoSection(title: "Selection") {
                    InfoRow(label: "Items", value: "\(items.count)")
                    InfoRow(
                        label: "Total Size",
                        value: ByteCountFormatter.string(
                            fromByteCount: model.selectedItemsByteCount, countStyle: .file
                        )
                    )
                    ForEach(kindBreakdown(items), id: \.0) { kind, count in
                        InfoRow(label: kind.displayName, value: "\(count)")
                    }
                }

                TagsSection(model: model, item: nil)
                SectionSeparator()
                RenameSection(model: model, item: nil)

                if items.contains(where: { $0.kind == .image || $0.kind == .video }) {
                    SectionSeparator()
                }
                if items.contains(where: { $0.kind == .image }) {
                    ExportSection(model: model, item: nil)
                }
                if items.contains(where: { $0.kind == .video }) {
                    VideoExportSection(model: model, item: nil)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// A small stacked thumbnail motif for a multi-selection, hinting at how
    /// many items are selected without rendering a full gallery.
    @ViewBuilder
    private func thumbnailStack(_ items: [MediaItem]) -> some View {
        ZStack {
            ForEach(Array(items.prefix(3).enumerated().reversed()), id: \.element.id) { index, item in
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.12))
                    .overlay {
                        Image(systemName: item.kind.fallbackSymbol)
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 120, height: 120)
                    .offset(x: CGFloat(index) * 10, y: CGFloat(index) * 10)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
    }

    /// Counts of each media kind in the selection, in a stable order, omitting
    /// kinds not present.
    private func kindBreakdown(_ items: [MediaItem]) -> [(MediaKind, Int)] {
        var counts: [MediaKind: Int] = [:]
        for item in items { counts[item.kind, default: 0] += 1 }
        let order: [MediaKind] = [.image, .video, .pdf, .audio, .markdown, .text, .other]
        return order.compactMap { kind in
            guard let c = counts[kind], c > 0 else { return nil }
            return (kind, c)
        }
    }
}

/// The single-item detail body. Split into its own view so it can own the
/// metadata-probe `@State` and task lifecycle keyed to the item.
private struct SingleItemInfo: View {
    var model: BrowserModel
    let item: MediaItem

    @State private var metadata: MediaMetadata = .empty
    @State private var thumbnail: NSImage?
    @State private var exif: ImageEXIF = .empty

    /// Which tab images show: the summary ("info") or every metadata field
    /// ("exif"). Persisted so the choice sticks while browsing.
    @AppStorage("infoSidebarTab") private var tab: String = "info"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                preview

                if item.kind == .image {
                    Picker("Section", selection: $tab) {
                        Text("Info").tag("info")
                        Text("EXIF").tag("exif")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                if item.kind == .image && tab == "exif" {
                    EXIFTab(model: model, item: item)
                } else {
                    infoSections
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Resolve metadata the same way list rows do: read any cached value
        // synchronously, then probe only when it's an image/video and missing.
        .onChange(of: item.id, initial: true) { _, _ in
            metadata = MediaMetadataCache.cached(for: item.url) ?? .empty
            thumbnail = nil
            exif = .empty
        }
        .task(id: metadataNeedsProbe ? item.id : nil) { await probeMetadata() }
        .task(id: item.id) { await loadThumbnail() }
        .task(id: item.kind == .image ? item.id : nil) { await probeEXIF() }
    }

    /// The summary tab: general info, dates, camera, tags, OCR, location, and
    /// the rename/export tools.
    @ViewBuilder
    private var infoSections: some View {
        VStack(alignment: .leading, spacing: 16) {
                InfoSection(title: "General") {
                    NameRow(model: model, item: item)
                    InfoRow(label: "Kind", value: kindLabel)
                    InfoRow(
                        label: "Size",
                        value: ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file)
                    )
                    if let dimensions = metadata.pixelSize?.displayString {
                        InfoRow(label: "Dimensions", value: dimensions)
                    }
                    if item.kind == .video, let duration = metadata.duration {
                        InfoRow(label: "Length", value: durationString(duration))
                    }
                    if item.kind == .video, let codec = metadata.codec {
                        InfoRow(label: "Codec", value: codec.uppercased())
                    }
                    if item.kind == .video, let bitrate = metadata.bitrate {
                        InfoRow(label: "Bitrate", value: bitrateString(bitrate))
                    }
                }

                InfoSection(title: "Dates") {
                    InfoRow(label: "Created", value: dateString(item.creationDate))
                    InfoRow(label: "Modified", value: dateString(item.modificationDate))
                }

                if item.kind == .image, exif.hasAny {
                    exifSection
                }

                SectionSeparator()
                TagsSection(model: model, item: item)
                if item.kind == .image {
                    InfoSection(title: "Recognized Text") {
                        if let text = model.ocrText[item.id] {
                            if text.isEmpty {
                                Text("No text found.")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            } else {
                                HStack {
                                    Button("Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(text, forType: .string)
                                    }
                                    Button("Browse All…") { model.showOCRPanel = true }
                                }
                                .controlSize(.small)
                                SelectableTextView(text: text)
                            }
                        } else {
                            Button("Extract Text", systemImage: "text.viewfinder") {
                                model.recognizeTextInSelection(item)
                            }
                            .controlSize(.small)
                            .disabled(model.isClassifying)
                        }
                    }
                }

                SectionSeparator()
                InfoSection(title: "Location") {
                    Text(item.url.path)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Reveal in Finder") { model.revealInFinder(item) }
                        .controlSize(.small)
                        .padding(.top, 2)
                }

                SectionSeparator()
                RenameSection(model: model, item: item)

                if item.kind == .image || item.kind == .video {
                    SectionSeparator()
                }
                if item.kind == .image {
                    ExportSection(model: model, item: item)
                }
                if item.kind == .video {
                    VideoExportSection(model: model, item: item)
                }
        }
    }

    /// Camera / shooting metadata, shown only for images that carry EXIF.
    @ViewBuilder
    private var exifSection: some View {
        InfoSection(title: "Camera") {
            if let date = exif.dateTaken {
                InfoRow(label: "Taken", value: dateString(date))
            }
            if let make = exif.cameraMake, let model = exif.cameraModel {
                // Many models already include the make (e.g. "Canon EOS R6");
                // avoid repeating it.
                let combined = model.localizedCaseInsensitiveContains(make) ? model : "\(make) \(model)"
                InfoRow(label: "Camera", value: combined)
            } else if let model = exif.cameraModel {
                InfoRow(label: "Camera", value: model)
            } else if let make = exif.cameraMake {
                InfoRow(label: "Camera", value: make)
            }
            if let lens = exif.lens {
                InfoRow(label: "Lens", value: lens)
            }
            if let focal = exif.focalLength {
                let value = exif.focalLength35mm.map { "\(focal) (\($0) eq.)" } ?? focal
                InfoRow(label: "Focal Length", value: value)
            }
            if let aperture = exif.aperture {
                InfoRow(label: "Aperture", value: aperture)
            }
            if let shutter = exif.shutterSpeed {
                InfoRow(label: "Shutter", value: shutter)
            }
            if let iso = exif.iso {
                InfoRow(label: "ISO", value: iso)
            }
            if let bias = exif.exposureBias, bias != "+0.0 EV" {
                InfoRow(label: "Exposure", value: bias)
            }
            if let flash = exif.flashFired {
                InfoRow(label: "Flash", value: flash ? "Fired" : "Off")
            }
            if let colorSpace = exif.colorSpace {
                InfoRow(label: "Color", value: colorSpace)
            }
        }
    }

    @ViewBuilder
    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.12))
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .padding(4)
            } else {
                Image(systemName: item.kind.fallbackSymbol)
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
            }
            if item.kind == .video {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.white, .black.opacity(0.5))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 180)
    }

    private var kindLabel: String {
        // `displayName` is plural ("Images"); singularize the common case.
        let ext = item.url.pathExtension.uppercased()
        let base: String
        switch item.kind {
        case .image: base = "Image"
        case .video: base = "Video"
        case .pdf: base = "PDF"
        case .audio: base = "Audio"
        case .markdown: base = "Markdown"
        case .text: base = "Text"
        case .other: base = "File"
        }
        return ext.isEmpty ? base : "\(base) · \(ext)"
    }


    private var metadataNeedsProbe: Bool {
        guard item.kind == .video || item.kind == .image else { return false }
        return MediaMetadataCache.cached(for: item.url) == nil
    }

    private func probeMetadata() async {
        guard item.kind == .video || item.kind == .image else { return }
        metadata = await VideoMetadataProvider.shared.metadata(for: item.url, kind: item.kind)
    }

    private func probeEXIF() async {
        guard item.kind == .image else { return }
        let result = await ImageEXIFProvider.shared.exif(for: item.url)
        // Guard against a late result from a previously-selected image.
        if item.kind == .image { exif = result }
    }

    private func loadThumbnail() async {
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let target = CGSize(width: 240, height: 240)
        if let result = await ThumbnailProvider.shared.thumbnail(
            for: item.url, size: target, scale: scale,
            method: model.thumbnailMethod, videoPosition: model.videoThumbnailPosition
        ) {
            thumbnail = result
        }
    }

    private func dateString(_ date: Date) -> String {
        guard date != .distantPast else { return "—" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Formats a clip length in seconds as H:MM:SS (dropping the hours field
    /// when under an hour), e.g. "3:07" or "1:02:45".
    private func durationString(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    /// Formats an overall bitrate (bits per second) as Mbps or kbps, e.g.
    /// "12.4 Mbps" or "850 kbps".
    private func bitrateString(_ bitsPerSecond: Int64) -> String {
        let mbps = Double(bitsPerSecond) / 1_000_000
        if mbps >= 1 {
            return String(format: "%.1f Mbps", mbps)
        }
        let kbps = Double(bitsPerSecond) / 1_000
        return String(format: "%.0f kbps", kbps)
    }
}

/// Export controls for the current image selection, embedded in the sidebar.
/// Mirrors the "Export Images As" menu — format, resolution, and a
/// remove-metadata toggle — but inline, with a button that prompts for a
/// destination folder and runs the export. Shown only when the target contains
/// at least one image.
///
/// `item` scopes the export: `nil` exports the whole selection (multi-select
/// case); a specific item exports just that one (single-item case). While an
/// export is running the controls disable and a progress readout appears.
private struct ExportSection: View {
    @Bindable var model: BrowserModel
    var item: MediaItem?

    var body: some View {
        InfoSection(title: "Export Image") {
          // Extra vertical spacing between the export controls so they don't
          // crowd together.
          VStack(alignment: .leading, spacing: 12) {
            Picker("Format", selection: $model.exportFormat) {
                ForEach(ImageCopyFormat.allCases, id: \.self) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            Picker("Resolution", selection: $model.exportScale) {
                ForEach(ImageCopyScale.allCases, id: \.self) { scale in
                    Text(scale.displayName).tag(scale)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            // The preset is ignored when a custom long edge is in effect, so
            // dim it to make the override obvious.
            .disabled(model.exportUseCustomLongEdge)

            // Custom long-edge override: cap the longest edge to an exact pixel
            // width the user types. Never upscales a smaller source.
            Toggle("Custom Long Edge", isOn: $model.exportUseCustomLongEdge)
                .controlSize(.small)

            if model.exportUseCustomLongEdge {
                HStack(spacing: 6) {
                    // ↑/↓ adjust by 10 px (Shift = 100 px).
                    SteppableIntField(
                        value: $model.exportCustomLongEdge,
                        range: 1...100_000,
                        step: 10,
                        width: 90
                    )
                    Text("px")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }

            // JPEG compression quality (0–100). Only shown for JPEG — PNG is
            // lossless, so quality doesn't apply. A field + stepper (rather than
            // a slider) keeps the row free of the slider's track line.
            if model.exportFormat == .jpeg {
                HStack(spacing: 6) {
                    Text("Quality")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // ↑/↓ adjust by 1 (Shift = 10); the stepper nudges by 5.
                    SteppableIntField(
                        value: $model.exportJPEGQuality,
                        range: 0...100,
                        step: 1
                    )
                    Stepper(
                        "",
                        value: $model.exportJPEGQuality,
                        in: 0...100,
                        step: 5
                    )
                    .labelsHidden()
                    .controlSize(.small)
                    Spacer()
                }
            }

            // PNG has no EXIF container, so stripping is moot for it.
            Toggle("Remove EXIF / Metadata", isOn: $model.exportStripsMetadata)
                .controlSize(.small)
                .disabled(!model.exportFormat.canCarryMetadata)

            if model.isExportingImages {
                HStack(spacing: 6) {
                    ProgressView(value: Double(model.exportProgress),
                                 total: Double(max(1, model.exportTotal)))
                        .progressViewStyle(.linear)
                    Text("\(model.exportProgress)/\(model.exportTotal)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            } else {
                Button {
                    model.exportImagesToChosenFolder(item)
                } label: {
                    Label("Export to Folder…", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .padding(.top, 2)

                // Quick re-export to the last-used folder, no prompt. Only
                // enabled once a folder has been chosen this session.
                if model.canQuickExport(item), let dir = model.lastExportDirectory {
                    Button {
                        model.quickExport(item)
                    } label: {
                        Label("Quick Export to \(dir.lastPathComponent)",
                              systemImage: "bolt")
                            .frame(maxWidth: .infinity)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .controlSize(.small)
                    .help("Export again to \(dir.path) without choosing a folder.")
                }
            }
          }
        }
    }
}

/// Export controls for the current video selection, embedded in the sidebar.
/// Mirrors `ExportSection` but for video: a resolution preset (1080p / 720p)
/// and buttons that transcode the selection to a chosen folder (audio copied,
/// video rescaled). Shown only when the target contains at least one video.
///
/// `item` scopes the export like `ExportSection`: `nil` exports the whole
/// selection, a specific item exports just that one.
private struct VideoExportSection: View {
    @Bindable var model: BrowserModel
    var item: MediaItem?

    var body: some View {
        InfoSection(title: "Export Video") {
            Picker("Resolution", selection: $model.exportVideoResolution) {
                ForEach(VideoTranscoder.Resolution.allCases, id: \.self) { res in
                    Text(res.displayName).tag(res)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            Picker("Codec", selection: $model.exportVideoCodec) {
                ForEach(VideoTranscoder.Codec.allCases, id: \.self) { codec in
                    Text(codec.displayName).tag(codec)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            // Rate control: constant quality (fixed perceptual quality, varies
            // file size) vs. an automatic bitrate.
            Toggle("Constant Quality", isOn: $model.exportVideoUseConstantQuality)
                .controlSize(.small)

            if model.exportVideoUseConstantQuality {
                HStack(spacing: 6) {
                    Text("CQ")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    // ↑/↓ adjust by 1 (Shift = 10); the stepper nudges by 5.
                    SteppableIntField(
                        value: $model.exportVideoConstantQuality,
                        range: 0...100,
                        step: 1
                    )
                    Stepper(
                        "",
                        value: $model.exportVideoConstantQuality,
                        in: 0...100,
                        step: 5
                    )
                    .labelsHidden()
                    .controlSize(.small)
                    Spacer()
                }
                Text("0–100, higher is better quality and larger files.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            Text(codecHint)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            // The buttons always enqueue — transcodes run in the queue (shown
            // at the bottom of the sidebar), so you can keep adding videos
            // while others encode.
            Button {
                model.exportVideosToChosenFolder(item)
            } label: {
                Label(addLabel, systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .padding(.top, 2)

            if model.canQuickExportVideo(item), let dir = model.lastExportDirectory {
                Button {
                    model.quickExportVideo(item)
                } label: {
                    Label("Quick Add to \(dir.lastPathComponent)", systemImage: "bolt")
                        .frame(maxWidth: .infinity)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .controlSize(.small)
                .help("Queue a transcode to \(dir.path) without choosing a folder.")
            }
        }
    }

    /// The primary button's label: "Add to Queue" when something is already
    /// transcoding/queued, else the plain "Export to Folder…".
    private var addLabel: String {
        model.hasPendingVideoExports ? "Add to Export Queue…" : "Export to Folder…"
    }

    /// A one-line description of the selected codec, so the user understands
    /// the compatibility/speed tradeoff. Rescaling + audio copy applies to both.
    private var codecHint: String {
        switch model.exportVideoCodec {
        case .h264:
            return "Rescales video, copies audio. MP4 / H.264 — widely compatible, software encode (slower)."
        case .hevcVideoToolbox:
            return "Rescales video, copies audio. MP4 / H.265 — hardware encode (much faster), smaller files."
        }
    }
}

/// The transcode queue, pinned to the bottom of the sidebar. Lists every
/// queued / in-progress / finished job with its source name and status, so the
/// user always sees exactly which video is being transcoded — independent of
/// whatever is currently selected. Scrolls when the queue is long.
private struct VideoExportQueueView: View {
    @Bindable var model: BrowserModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Transcode Queue")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                if model.hasPendingVideoExports {
                    ProgressView()
                        .controlSize(.mini)
                }
                Spacer()
                Text(summary)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            ScrollView {
                VStack(spacing: 4) {
                    ForEach(model.videoExportQueue) { job in
                        VideoExportQueueRow(job: job) {
                            model.removeVideoExportJob(job.id)
                        }
                    }
                }
            }
            .frame(maxHeight: 160)

            HStack(spacing: 12) {
                if model.videoExportQueue.contains(where: { $0.status.isFinished }) {
                    Button("Clear Finished") { model.clearFinishedVideoExports() }
                        .controlSize(.small)
                        .buttonStyle(.borderless)
                }
                Spacer()
                Button("Remove All") { model.clearVideoExportQueue() }
                    .controlSize(.small)
                    .buttonStyle(.borderless)
                    .help("Cancel any running transcode and clear the queue.")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// "1 of 3" while draining, else a finished count.
    private var summary: String {
        let total = model.videoExportQueue.count
        let finished = model.videoExportQueue.filter { $0.status.isFinished }.count
        if model.hasPendingVideoExports {
            return "\(finished + 1) of \(total)"
        }
        return "\(finished)/\(total) done"
    }
}

/// A single row in the transcode queue: a status glyph (or spinner), the
/// source file name, an inline progress bar while it's encoding, and a
/// remove/cancel button (drops a queued or finished job, cancels an active one).
private struct VideoExportQueueRow: View {
    let job: BrowserModel.VideoExportJob
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                statusGlyph
                Text(job.name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                // Every job can be removed: a queued/finished one is dropped,
                // an in-flight one is cancelled.
                Button {
                    onRemove()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(job.status.isActive ? "Cancel transcode" : "Remove from queue")
            }
            if case .transcoding(let fraction) = job.status {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
            }
        }
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch job.status {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .transcoding:
            ProgressView()
                .controlSize(.mini)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }
}

/// A numeric text field whose value can also be nudged with the Up/Down arrow
/// keys while it's focused (Up increments, Down decrements by `step`; Shift
/// makes a ×10 jump). The typed value is committed and clamped to `range` on
/// each change, and every adjustment stays within `range`.
///
/// Used for the export fields (quality, custom long edge, video CQ) so the user
/// can hold ↑/↓ to dial a value in instead of retyping it.
private struct SteppableIntField: View {
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var width: CGFloat = 56

    var body: some View {
        TextField("", value: $value, format: .number)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: width)
            // Clamp whatever is typed back into the valid range.
            .onChange(of: value) { _, newValue in
                let clamped = min(max(newValue, range.lowerBound), range.upperBound)
                if clamped != newValue { value = clamped }
            }
            // Arrow keys adjust the value; Shift makes a coarse (×10) step.
            .onKeyPress(.upArrow) { adjust(by: +effectiveStep()); return .handled }
            .onKeyPress(.downArrow) { adjust(by: -effectiveStep()); return .handled }
    }

    private func effectiveStep() -> Int {
        NSEvent.modifierFlags.contains(.shift) ? step * 10 : step
    }

    private func adjust(by delta: Int) {
        value = min(max(value + delta, range.lowerBound), range.upperBound)
    }
}

/// A full-width divider used to visually separate the major blocks of the
/// sidebar — the read-only file info, the bulk-rename tools, and the export
/// options — so the groups of controls don't blur into one long list. The
/// extra vertical padding carves out a little more breathing room than the
/// 16pt gap between sibling `InfoSection`s.
private struct SectionSeparator: View {
    var body: some View {
        Divider()
            .padding(.vertical, 12)
    }
}

/// A titled group of info rows with consistent spacing.
private struct InfoSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
            content
        }
    }
}

/// A single label/value row: muted label on the left, value on the right.
private struct InfoRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
    }
}

/// The file name with an inline editor for renaming just this file. Click the
/// pencil (or double-click the name) to edit; Return saves, Esc cancels.
private struct NameRow: View {
    var model: BrowserModel
    let item: MediaItem
    @State private var isEditing = false
    @State private var draft = ""
    @State private var error: String?
    @State private var isSaving = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isEditing {
                Text("Name").font(.callout).foregroundStyle(.secondary)
                TextField("File name", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .disabled(isSaving)
                    .onSubmit { Task { await save() } }
                    .onExitCommand { cancel() }
                HStack {
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Cancel") { cancel() }
                    Button("Rename") { Task { await save() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isSaving || draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .controlSize(.small)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("Name").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(item.name)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                    Button { begin() } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless)
                        .help("Rename this file")
                        .accessibilityLabel("Rename \(item.name)")
                }
                .font(.callout)
            }
        }
        // A different file was selected: drop any edit in progress.
        .onChange(of: item.id) { cancel() }
        // Single-key hotkeys (viewer and grid) stand down while typing here.
        .onChange(of: focused) { _, isFocused in model.isRenameFieldFocused = isFocused }
        .onDisappear { model.isRenameFieldFocused = false }
    }

    private func begin() {
        draft = item.name
        error = nil
        isEditing = true
        focused = true
        // Select the base name so the extension is kept by default.
        DispatchQueue.main.async {
            guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
            let stemLength = (item.name as NSString).deletingPathExtension.utf16.count
            editor.setSelectedRange(NSRange(location: 0, length: stemLength))
        }
    }

    private func cancel() {
        focused = false
        isEditing = false
        error = nil
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        let message = await model.renameFile(item, to: draft)
        isSaving = false
        if let message { error = message } else { isEditing = false }
    }
}

/// Bulk-rename controls embedded in the info sidebar. Works for both a single
/// file and a multi-selection: it operates on whatever `BrowserModel` resolves
/// as the rename targets (`item` scopes a single-item panel; `nil` targets the
/// whole selection, matching the export sections' convention).
///
/// Each enabled component (prepend / append / find & replace / number sequence /
/// parent folder / current date) composes into the new name, and a live preview shows the first
/// couple of results before anything touches disk. The number sequence follows
/// on-screen order so it lines up with what the user sees in the grid.
private struct RenameSection: View {
    @Bindable var model: BrowserModel
    var item: MediaItem?

    // The rename settings live on the model (per window/tab lifetime) so they
    // survive the section being torn down and rebuilt as the selection changes
    // — deselecting everything no longer resets them. `config` reads the model;
    // the controls bind through `$model.renameConfig`.
    private var config: BulkRenameConfig { model.renameConfig }
    @State private var isRenaming = false
    // Re-evaluated on each render so the date preview stays current; captured
    // once at apply time inside the model.
    private var previewDate: Date { Date() }

    var body: some View {
        InfoSection(title: "Bulk Rename") {
            VStack(alignment: .leading, spacing: 12) {
                prependAppend
                subDivider
                findReplaceControls
                subDivider
                numberingControls
                subDivider
                parentFolderControls
                dateControls
                subDivider
                preview
                renameButton
            }
        }
    }

    /// A lighter, inset divider for separating the sub-groups *within* the
    /// Bulk Rename block. Kept visually distinct from the full-width
    /// `SectionSeparator` that divides the sidebar's major blocks, so the
    /// grouping reads as a hierarchy rather than one flat run of dividers.
    private var subDivider: some View {
        Divider()
            .opacity(0.4)
            .padding(.horizontal, 8)
    }

    // MARK: Prepend / append

    @ViewBuilder
    private var prependAppend: some View {
        labeledField("Prepend", text: $model.renameConfig.prepend, placeholder: "text before")
        labeledField("Append", text: $model.renameConfig.append, placeholder: "text after")
    }

    // MARK: Find & replace

    @ViewBuilder
    private var findReplaceControls: some View {
        labeledField("Find", text: $model.renameConfig.findText, placeholder: "text to replace")
        labeledField("Replace", text: $model.renameConfig.replaceText, placeholder: "replacement")
        Toggle("Case Sensitive", isOn: $model.renameConfig.replaceCaseSensitive)
            .controlSize(.small)
            .disabled(config.findText.isEmpty)
    }

    private func labeledField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 60, alignment: .leading)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
        }
    }

    // MARK: Number sequence

    @ViewBuilder
    private var numberingControls: some View {
        Toggle("Number Sequence", isOn: $model.renameConfig.numbering)
            .controlSize(.small)

        if config.numbering {
            VStack(alignment: .leading, spacing: 6) {
                affixPicker(selection: $model.renameConfig.numberAffix)

                HStack(spacing: 6) {
                    stepperRow("Start", value: $model.renameConfig.numberStart, range: 0...1_000_000)
                }
                HStack(spacing: 6) {
                    stepperRow("Step", value: $model.renameConfig.numberStep, range: 1...1000)
                }
                HStack(spacing: 6) {
                    stepperRow("Digits", value: $model.renameConfig.numberPadding, range: 1...8)
                }
            }
            .padding(.leading, 4)
        }
    }

    private func stepperRow(_ label: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .leading)
            TextField("", value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .multilineTextAlignment(.trailing)
                .frame(width: 60)
                .onChange(of: value.wrappedValue) { _, newValue in
                    let clamped = min(max(newValue, range.lowerBound), range.upperBound)
                    if clamped != newValue { value.wrappedValue = clamped }
                }
            Stepper("", value: value, in: range)
                .labelsHidden()
                .controlSize(.small)
            Spacer()
        }
    }

    // MARK: Parent folder

    @ViewBuilder
    private var parentFolderControls: some View {
        Toggle("Parent Folder Name", isOn: $model.renameConfig.parentFolder)
            .controlSize(.small)
        if config.parentFolder {
            affixPicker(selection: $model.renameConfig.parentFolderAffix)
                .padding(.leading, 4)
        }
    }

    // MARK: Date

    @ViewBuilder
    private var dateControls: some View {
        Toggle("Current Date", isOn: $model.renameConfig.date)
            .controlSize(.small)
        if config.date {
            VStack(alignment: .leading, spacing: 6) {
                affixPicker(selection: $model.renameConfig.dateAffix)
                Picker("Format", selection: $model.renameConfig.dateFormat) {
                    ForEach(RenameDateFormat.allCases, id: \.self) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
            }
            .padding(.leading, 4)
        }
    }

    private func affixPicker(selection: Binding<RenameAffix>) -> some View {
        Picker("Position", selection: selection) {
            ForEach(RenameAffix.allCases, id: \.self) { affix in
                Text(affix.displayName).tag(affix)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
    }

    // MARK: Preview

    @ViewBuilder
    private var preview: some View {
        let plans = model.renamePreview(using: config, item: item, now: previewDate)
        let changing = plans.filter(\.isChange)

        if !config.hasAnyComponent {
            Text("Add a component to preview new names.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        } else if changing.isEmpty {
            Text("No names would change.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Preview")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(changing.prefix(3)) { plan in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(plan.originalName)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Text(plan.newName)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        // XMP sidecars renamed along with the RAW.
                        ForEach(plan.sidecars, id: \.source) { sidecar in
                            HStack(spacing: 3) {
                                Image(systemName: "doc.badge.gearshape")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                Text(sidecar.destination.lastPathComponent)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .padding(.leading, 14)
                            .help("Sidecar \(sidecar.source.lastPathComponent) is renamed with the image")
                        }
                    }
                }
                if changing.count > 3 {
                    Text("+\(changing.count - 3) more")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: Apply

    @ViewBuilder
    private var renameButton: some View {
        let changingCount = model.renamePreview(using: config, item: item, now: previewDate)
            .filter(\.isChange).count

        Button {
            isRenaming = true
            Task {
                await model.renameSelection(using: config, item: item)
                isRenaming = false
            }
        } label: {
            HStack {
                if isRenaming {
                    ProgressView().controlSize(.mini)
                }
                Text(buttonTitle(changingCount))
                    .frame(maxWidth: .infinity)
            }
        }
        .controlSize(.small)
        .disabled(isRenaming || !config.hasAnyComponent || changingCount == 0 || !model.canRenameSelection)
        .padding(.top, 2)
    }

    private func buttonTitle(_ count: Int) -> String {
        guard count > 0 else { return "Rename" }
        return count == 1 ? "Rename 1 File" : "Rename \(count) Files"
    }
}

// MARK: - EXIF tab

/// The info sidebar's EXIF tab: every metadata field embedded in the image
/// (EXIF, TIFF, GPS, maker notes, embedded XMP), plus — for camera RAW — the
/// XMP sidecar Loupe saves tags into, where each keyword and the label can be
/// removed from the file. Removal is an explicit, immediate write; the
/// sidecar is otherwise only changed by "Save Tags to XMP Sidecar".
private struct EXIFTab: View {
    var model: BrowserModel
    let item: MediaItem

    @State private var groups: [MetadataGroup] = []
    @State private var sidecar: XMPSidecar.Contents?
    @State private var loaded = false

    /// Reload when the item changes or any sidecar write lands.
    private struct LoadKey: Hashable {
        let url: URL
        let revision: Int
    }

    private var isRAW: Bool { ImageDecoding.isRAW(item.url) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isRAW {
                sidecarSection
            }
            if loaded && groups.isEmpty {
                Text("No embedded metadata.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { group in
                InfoSection(title: group.title) {
                    ForEach(group.rows) { row in
                        InfoRow(label: row.label, value: row.value)
                    }
                }
            }
        }
        .task(id: LoadKey(url: item.url, revision: model.xmpSidecarRevision)) { await load() }
    }

    // MARK: Sidecar

    @ViewBuilder
    private var sidecarSection: some View {
        InfoSection(title: "XMP Sidecar") {
            if hasUnsavedTagChanges {
                HStack {
                    Label("Unsaved tag changes", systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Save to Sidecar") { model.saveTagsToXMPSidecars(for: [item.id]) }
                        .controlSize(.small)
                }
            }
            if let sidecar {
                InfoRow(label: "File", value: sidecar.sidecarURL.lastPathComponent)
                if sidecar.keywords.isEmpty {
                    InfoRow(label: "Keywords", value: "None")
                } else {
                    Text("Keywords")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ForEach(sidecar.keywords, id: \.self) { keyword in
                        removableRow(
                            symbol: "tag",
                            text: keyword,
                            ownedByLoupe: sidecar.loupeKeywords.contains(keyword),
                            help: "Remove “\(keyword)” from the sidecar file"
                        ) {
                            model.removeXMPKeyword(keyword, from: item.url)
                        }
                    }
                }
                if let label = sidecar.label {
                    Text("Label")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    removableRow(
                        symbol: "circle.fill",
                        text: label,
                        ownedByLoupe: sidecar.loupeLabel != nil,
                        help: "Remove the “\(label)” label from the sidecar file"
                    ) {
                        model.removeXMPLabel(from: item.url)
                    }
                }
                ForEach(sidecar.otherProperties, id: \.name) { property in
                    InfoRow(label: property.name, value: property.value)
                }
            } else if loaded {
                Text("No sidecar file. Use Save Tags to XMP Sidecar to write this image’s tags.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// A keyword/label row with a remove button. Entries Loupe wrote are
    /// marked so it's clear which ones a save would also manage.
    private func removableRow(
        symbol: String, text: String, ownedByLoupe: Bool, help: String,
        remove: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            Text(text)
                .textSelection(.enabled)
            if ownedByLoupe {
                Text("Loupe")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
            }
            Spacer()
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(help)
        }
        .font(.callout)
    }

    /// True when the item's in-session tags differ from what Loupe last wrote
    /// to the sidecar, i.e. "Save Tags to XMP Sidecar" would change the file.
    private var hasUnsavedTagChanges: Bool {
        guard loaded else { return false }
        let current = Set(model.textTags(item.id).map { $0.lowercased() })
        let saved = Set((sidecar?.loupeKeywords ?? []).map { $0.lowercased() })
        let currentLabel = model.colorTag(item.id)?.displayName.lowercased()
        let savedLabel = sidecar?.loupeLabel?.lowercased()
        return current != saved || currentLabel != savedLabel
    }

    private func load() async {
        let url = item.url
        let raw = isRAW
        if groups.isEmpty || sidecar?.sidecarURL.deletingPathExtension().lastPathComponent
            != url.deletingPathExtension().lastPathComponent {
            loaded = false
        }
        let (groups, sidecar) = await Task.detached(priority: .userInitiated) {
            (ImageMetadataReader.groups(for: url), raw ? XMPSidecar.read(for: url) : nil)
        }.value
        guard url == item.url else { return }
        self.groups = groups
        self.sidecar = sidecar
        loaded = true
    }
}


/// Editable color and text tags for the selection (or one item). Color
/// swatches and tag chips toggle on click; the field adds a new text tag.
/// A filled swatch or chip means every target carries it.
private struct TagsSection: View {
    var model: BrowserModel
    /// The single item shown, or `nil` to act on the whole multi-selection.
    let item: MediaItem?
    @State private var draft = ""
    @FocusState private var draftFocused: Bool

    private var targetIDs: [MediaItem.ID] {
        if let item { return [item.id] }
        return model.selectedMediaItems.map(\.id)
    }

    var body: some View {
        InfoSection(title: "Tags") {
            if let item, model.isFlagged(item.id) {
                InfoRow(label: "Flagged", value: "Yes")
            }
            HStack(spacing: 8) {
                ForEach(ColorTag.allInHotkeyOrder, id: \.self) { tag in
                    swatch(tag)
                }
                Spacer(minLength: 0)
            }
            if !model.allTextTags.isEmpty {
                TagFlowLayout(spacing: 5) {
                    ForEach(model.allTextTags, id: \.self) { name in
                        chip(name)
                    }
                }
            }
            TextField("Add tag…", text: $draft)
                .textFieldStyle(.plain)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .foregroundStyle(.primary)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(draftFocused ? Color.accentColor : Color(nsColor: .separatorColor),
                                      lineWidth: draftFocused ? 2 : 1)
                )
                .focused($draftFocused)
                .onChange(of: draftFocused) { _, focused in model.isTagFieldFocused = focused }
                .onDisappear { model.isTagFieldFocused = false }
                .padding(.top, 6)
                .onSubmit {
                    model.addTextTag(draft, item: item)
                    draft = ""
                }
        }
    }

    private func swatch(_ tag: ColorTag) -> some View {
        let ids = targetIDs
        let on = !ids.isEmpty && ids.allSatisfy { model.colorTag($0) == tag }
        return Button {
            model.toggleColorTag(tag, item: item)
        } label: {
            Circle()
                .fill(on ? tag.color : tag.color.opacity(0.25))
                .overlay(Circle().strokeBorder(tag.color, lineWidth: 1.5))
                .frame(width: 18, height: 18)
        }
        .buttonStyle(.plain)
        .help(on ? "Remove \(tag.displayName) tag" : "Tag \(tag.displayName)")
        .accessibilityLabel(tag.displayName)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func chip(_ name: String) -> some View {
        let on = model.allTargetsHaveTextTag(name, item: item)
        return Button {
            model.toggleTextTag(name, item: item)
        } label: {
            Text(name)
                .font(.caption)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(on ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(on ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Wraps children onto new lines when they exceed the available width.
private struct TagFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
