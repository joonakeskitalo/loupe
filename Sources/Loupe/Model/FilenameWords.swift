import Foundation

/// Splits filenames into lowercase words for the "common words" filter.
enum FilenameWords {
    /// Shortest word offered as a filter; single characters are noise.
    static let minLength = 2

    /// The distinct words in a file's name, ignoring its extension. Anything
    /// that isn't a letter or digit separates words (spaces, `-`, `_`, `.`,
    /// `+`, commas, brackets and so on).
    static func words(in url: URL) -> Set<String> {
        words(inName: url.deletingPathExtension().lastPathComponent)
    }

    static func words(inName stem: String) -> Set<String> {
        var out: Set<String> = []
        var current = String.UnicodeScalarView()
        func flush() {
            if current.count >= minLength { out.insert(String(current).lowercased()) }
            current.removeAll(keepingCapacity: true)
        }
        for scalar in stem.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.append(scalar)
            } else {
                flush()
            }
        }
        flush()
        return out
    }

    /// Words shared by at least two of `urls` (plus any in `keep`), most
    /// common first, with their file counts. Pure and thread-safe.
    static func commonWords(in urls: [URL], keep: Set<String>) -> [(word: String, count: Int)] {
        var counts: [String: Int] = [:]
        for url in urls {
            for word in words(in: url) { counts[word, default: 0] += 1 }
        }
        for word in keep where counts[word] == nil { counts[word] = 0 }
        return counts
            .filter { $0.value >= 2 || keep.contains($0.key) }
            .map { (word: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
    }
}
