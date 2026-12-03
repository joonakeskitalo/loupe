import SwiftUI

/// A single filter chip. A plain click replaces the filter with this chip;
/// Shift- or Command-click adds/removes it (multi-select). `action` receives
/// `additive = true` when a modifier key was held.
struct FilterChip: View {
    let title: String
    var systemImage: String? = nil
    var count: Int? = nil
    let isSelected: Bool
    let action: (_ additive: Bool) -> Void

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption)
            }
            Text(title)
                .font(.callout)
            if let count {
                Text("\(count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isSelected ? Color.white.opacity(0.85) : .secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .foregroundStyle(isSelected ? Color.white : Color.primary)
        .background(
            Capsule().fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.15))
        )
        .overlay(
            Capsule().stroke(
                isSelected ? Color.clear : Color.secondary.opacity(0.25),
                lineWidth: 1
            )
        )
        .contentShape(Capsule())
        // AppKit-level click so we can read the Shift/Command modifiers.
        .onClick(
            single: { mods in action(mods.shift || mods.command) },
            double: { mods in action(mods.shift || mods.command) }
        )
        .help("Click to filter by this; Shift- or ⌘-click to select multiple")
    }
}

/// A horizontally scrolling bar of type and extension filter chips. Shown above
/// the grid; hidden when the current scope has no items to filter.
struct FilterBar: View {
    @Bindable var model: BrowserModel
    /// Whether the row of filename-word chips is showing (remembered).
    @AppStorage("showWordFilterBar") private var showWordBar = false

    var body: some View {
        let kinds = model.availableKindChips
        let exts = model.availableExtensionChips

        // Only worth showing when there's more than one thing to distinguish —
        // but always keep the bar up while a filter is active, otherwise
        // changing to a folder whose scope has just one kind would hide the bar
        // (and its Clear button) with the filter still silently applied.
        if kinds.count > 1 || exts.count > 1 || model.hasActiveChipFilters
            || kinds.reduce(0, { $0 + $1.count }) > 1 {
            VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(kinds) { chip in
                        FilterChip(
                            title: chip.kind.displayName,
                            systemImage: chip.kind.fallbackSymbol,
                            count: chip.count,
                            isSelected: model.selectedKinds.contains(chip.kind)
                        ) { additive in
                            model.selectKind(chip.kind, additive: additive)
                        }
                    }

                    if !kinds.isEmpty && !exts.isEmpty {
                        Divider().frame(height: 20)
                    }

                    ForEach(exts) { chip in
                        FilterChip(
                            title: ".\(chip.ext)",
                            count: chip.count,
                            isSelected: model.selectedExtensions.contains(chip.ext)
                        ) { additive in
                            model.selectExtension(chip.ext, additive: additive)
                        }
                    }

                    Divider().frame(height: 20)
                    wordsToggle
                    // Note: AI category and person filters live in the sidebar
                    // (as expandable Categories/People lists), not here — those
                    // lists can grow long, so the sidebar suits them better.

                    if model.hasActiveChipFilters {
                        Divider().frame(height: 20)
                        Button {
                            model.clearChipFilters()
                        } label: {
                            Label("Clear", systemImage: "xmark.circle.fill")
                                .font(.callout)
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Clear type, extension and word filters")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(.bar)
            .overlay(alignment: .bottom) {
                Divider()
            }
            if showWordBar {
                WordBar(model: model)
            }
            }
        }
    }

    /// Shows or hides the row of filename-word chips.
    private var wordsToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { showWordBar.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "text.word.spacing").font(.caption)
                Text(model.selectedWords.isEmpty ? "Words" : "Words (\(model.selectedWords.count))")
                    .font(.callout)
                Image(systemName: showWordBar ? "chevron.up" : "chevron.down").font(.caption2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(showWordBar ? Color.white : Color.primary)
            .background(Capsule().fill(showWordBar ? Color.accentColor : Color.secondary.opacity(0.15)))
            .overlay(Capsule().stroke(showWordBar ? Color.clear : Color.secondary.opacity(0.25), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(showWordBar ? "Hide the filename words bar" : "Show words that are common in file names")
    }
}

/// A row of chips for words shared by several file names in the current scope
/// (split on spaces, dashes, underscores, dots and other punctuation). Behaves
/// like the type and extension chips: click to filter by one word, Shift- or
/// ⌘-click to combine words (a file must contain all selected words).
private struct WordBar: View {
    @Bindable var model: BrowserModel
    @State private var chips: [BrowserModel.WordChip] = []
    @State private var loaded = false
    @State private var query = ""
    @State private var lastSearch = ""

    /// Cap on chips so a huge folder doesn't build thousands of views; the
    /// search field reaches the rest.
    private static let maxChips = 150

    /// Changes whenever the displayed files or the selected words change.
    private var refreshKey: Int {
        var hasher = Hasher()
        hasher.combine(model.displayedSetRevision)
        hasher.combine(model.selectedWords)
        return hasher.finalize()
    }

    private var visible: [BrowserModel.WordChip] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let matches = q.isEmpty ? chips : chips.filter { $0.word.contains(q) }
        // Selected words first so they stay in view.
        let selected = matches.filter { model.selectedWords.contains($0.word) }
        let rest = matches.filter { !model.selectedWords.contains($0.word) }
        return Array((selected + rest).prefix(Self.maxChips))
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("Find word", text: $query)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .frame(width: 110)
            if !loaded {
                ProgressView().controlSize(.small)
                Spacer()
            } else if chips.isEmpty {
                Text("No words shared by two or more files")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(visible) { chip in
                            FilterChip(
                                title: chip.word,
                                count: chip.count,
                                isSelected: model.selectedWords.contains(chip.word)
                            ) { additive in
                                model.selectWord(chip.word, additive: additive)
                            }
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        // Rebuilt in the background when the shown set changes (new folder,
        // search, filters).
        .task(id: refreshKey) {
            // Only debounce while the user is typing a search; chip clicks and
            // filter changes refresh straight away so the row and the grid
            // change together.
            if model.searchText != lastSearch {
                lastSearch = model.searchText
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
            }
            // Words among the files shown right now, so the chips follow the
            // search, type/extension filters and the selected words.
            let urls = model.displayedItemURLs()
            let keep = model.selectedWords
            let result = await Task.detached(priority: .userInitiated) {
                FilenameWords.commonWords(in: urls, keep: keep)
                    .map { BrowserModel.WordChip(word: $0.word, count: $0.count) }
            }.value
            if Task.isCancelled { return }
            chips = result
            loaded = true
        }
    }
}
