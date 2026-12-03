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
    @State private var showWords = false

    var body: some View {
        let kinds = model.availableKindChips
        let exts = model.availableExtensionChips

        // Only worth showing when there's more than one thing to distinguish —
        // but always keep the bar up while a filter is active, otherwise
        // changing to a folder whose scope has just one kind would hide the bar
        // (and its Clear button) with the filter still silently applied.
        if kinds.count > 1 || exts.count > 1 || model.hasActiveChipFilters
            || kinds.reduce(0, { $0 + $1.count }) > 1 {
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
                    wordsButton
                    ForEach(model.selectedWords.sorted(), id: \.self) { word in
                        FilterChip(title: word, systemImage: "textformat", isSelected: true) { _ in
                            model.toggleWord(word)
                        }
                    }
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
            .background(.bar)
            .overlay(alignment: .bottom) {
                Divider()
            }
        }
    }

    /// Opens the picker of words common to the file names in this scope.
    private var wordsButton: some View {
        Button {
            showWords.toggle()
        } label: {
            Label("Words", systemImage: "text.magnifyingglass")
                .font(.callout)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.secondary.opacity(0.15)))
        .overlay(Capsule().stroke(Color.secondary.opacity(0.25), lineWidth: 1))
        .help("Filter by words that appear in file names")
        .popover(isPresented: $showWords, arrowEdge: .bottom) {
            WordPicker(model: model)
        }
    }
}

/// Popover listing words found in several file names (split on spaces, dashes,
/// underscores, dots and other punctuation). Click words to select them; a file
/// must contain every selected word.
private struct WordPicker: View {
    @Bindable var model: BrowserModel
    @State private var chips: [BrowserModel.WordChip] = []
    @State private var loaded = false
    @State private var query = ""

    private var visible: [BrowserModel.WordChip] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let matches = q.isEmpty ? chips : chips.filter { $0.word.contains(q) }
        return Array(matches.prefix(300))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Common words in file names").font(.headline)
                Spacer()
                if !model.selectedWords.isEmpty {
                    Button("Clear") {
                        model.withFilterMutation { model.selectedWords = [] }
                    }
                    .buttonStyle(.link)
                }
            }
            TextField("Search words", text: $query)
                .textFieldStyle(.roundedBorder)
            if !loaded {
                ProgressView().frame(maxWidth: .infinity, minHeight: 80)
            } else if visible.isEmpty {
                Text(chips.isEmpty ? "No words shared by two or more files." : "No matching words.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                List(visible) { chip in
                    Button {
                        model.toggleWord(chip.word)
                    } label: {
                        HStack {
                            Image(systemName: model.selectedWords.contains(chip.word)
                                  ? "checkmark.square.fill" : "square")
                                .foregroundStyle(model.selectedWords.contains(chip.word)
                                                 ? Color.accentColor : .secondary)
                            Text(chip.word)
                            Spacer()
                            Text("\(chip.count)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
                .frame(height: 260)
            }
            Text("Files must contain all selected words.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 280)
        .task {
            // Build the list off the main thread so the popover opens at once.
            let urls = model.scopeItemURLs()
            let keep = model.selectedWords
            let result = await Task.detached(priority: .userInitiated) {
                FilenameWords.commonWords(in: urls, keep: keep)
                    .map { BrowserModel.WordChip(word: $0.word, count: $0.count) }
            }.value
            chips = result
            loaded = true
        }
    }
}
