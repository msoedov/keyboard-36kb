import Foundation

/// Ukrainian hints. The makes-sense models read only Latin letters, so this counts instead:
/// word frequencies for completion, the one or two words before for the next word.
final class Ukrainian {
    private static let alphabet = "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя'"
    private static let neighbours: [Character: Set<Character>] = {
        var spots: [Character: (row: Int, x: Double)] = [:]
        for (row, (keys, shift)) in zip(["йцукенгшщзхї", "фівапролджє", "ячсмитьбю"], [0.0, 0.25, 0.75]).enumerated() {
            for (column, key) in keys.enumerated() { spots[key] = (row, Double(column) + shift) }
        }
        return spots.mapValues { a in
            Set(spots.filter { abs($0.value.row - a.row) <= 1 && abs($0.value.x - a.x) <= 1.1 && $0.value != a }.keys)
        }
    }()

    private let sorted: [String]                   // lower case
    private var count: [String: Double] = [:]
    private var names: Set<String> = []
    private var follows: [String: (total: Double, next: [String: Double])] = [:]
    private var total = 0.0
    private let spelled: (String) -> Bool

    /// `spelled` says whether a word the list lacks is still a real one.
    init(directory: URL, spelled: @escaping (String) -> Bool) throws {
        self.spelled = spelled
        for line in try String(contentsOf: directory.appendingPathComponent("words.tsv"), encoding: .utf8)
            .split(separator: "\n") {
            let parts = line.split(separator: "\t")
            let word = parts[0].lowercased()
            count[word] = Double(parts[1])
            total += Double(parts[1])!
            if parts[0].first!.isUppercase { names.insert(word) }
        }
        sorted = count.keys.sorted()
        for line in try String(contentsOf: directory.appendingPathComponent("ngrams.tsv"), encoding: .utf8)
            .split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            var next: [String: Double] = [:]
            for pair in parts[2].split(separator: " ") {
                let colon = pair.lastIndex(of: ":")!
                next[String(pair[..<colon])] = Double(pair[pair.index(after: colon)...])
            }
            follows[String(parts[0])] = (Double(parts[1])!, next)
        }
    }

    /// Whether the last letter typed is Cyrillic.
    static func handles(_ context: String) -> Bool {
        guard let letter = context.last(where: \.isLetter)?.unicodeScalars.first else { return false }
        return (0x400...0x4FF).contains(letter.value)
    }

    private static func normal(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "ʼ", with: "'")
    }

    /// The listed words before the word being typed, nearest last, back to the last mark.
    private func history(_ before: Substring) -> [String] {
        var out: [String] = []
        for token in before.split(separator: " ").reversed().prefix(2) {
            let word = Self.normal(String(token))
            guard count[word] != nil else { break }
            out.insert(word, at: 0)
        }
        return out
    }

    /// The chance of each word after `history`: trigram over bigram over plain frequency.
    private func chances(_ history: [String], _ words: [String]) -> [String: Double] {
        var contexts = [history.last ?? ""]
        if history.count == 2 { contexts.append(history.joined(separator: " ")) }
        let layers = contexts.compactMap { follows[$0] }
        return Dictionary(uniqueKeysWithValues: words.map { word in
            var p = count[word, default: 0] / total
            for layer in layers {
                // the fewer times the context was seen, the more the shorter one counts
                let trust = layer.total / (layer.total + 5)
                p = trust * (layer.next[word] ?? 0) / layer.total + (1 - trust) * p
            }
            return (word, p)
        })
    }

    private func starting(_ prefix: String) -> [String] {
        var low = 0, high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] < prefix { low = mid + 1 } else { high = mid }
        }
        return Array(sorted[low...].prefix { $0.hasPrefix(prefix) })
    }

    /// The suggestion for Tab (nil for silence) and the words to pick from.
    func hints(_ context: String, count limit: Int = 3) -> (ghost: String?, words: [String]) {
        let typed = Predictor.wordInProgress(context)
        if typed.isEmpty, context.last != " " { return (nil, []) }
        let prefix = Self.normal(typed)
        let history = history(context.dropLast(typed.count))
        var candidates: [String]
        if prefix.isEmpty {
            let keys = [history.joined(separator: " "), history.last ?? ""]
            candidates = Array(Set(keys.flatMap { follows[$0].map { Array($0.next.keys) } ?? [] }))
        } else {
            candidates = starting(prefix).filter { $0 != prefix }
        }
        let scores = chances(history, candidates)
        let best = candidates.sorted { (scores[$0]!, $1) > (scores[$1]!, $0) }.prefix(limit)
        guard let first = best.first else { return (nil, []) }

        let words = best.map { shown($0, like: typed) }
        // the keyboard's rule: offer it when the keys saved outweigh the cost of a wrong guess
        var mass = scores.values.reduce(0, +)
        if prefix.isEmpty { mass = 1 } else { mass += (count[prefix] ?? 0) / total }
        let chance = scores[first]! / mass
        let rest = String(words[0].dropFirst(typed.count))
        let worth = chance * Double(rest.count - 1) - (1 - chance) * 2
        return (worth > 0 && words[0].hasPrefix(typed) ? rest : nil, words)
    }

    /// `word` with the capitals and apostrophes of what was typed.
    private func shown(_ word: String, like typed: String) -> String {
        var out = word
        if let mark = typed.first(where: { "’ʼ".contains($0) }) {
            out = out.replacingOccurrences(of: "'", with: String(mark))
        }
        if typed.count > 1, typed == typed.uppercased() { return out.uppercased() }
        if typed.first?.isUppercase == true || names.contains(word) {
            return out.prefix(1).uppercased() + out.dropFirst()
        }
        return out
    }

    /// The word the last one of `context` is a slip of, or nil to leave it.
    func fix(_ context: String) -> String? {
        var line = context[...]
        while line.last == " " { line = line.dropLast() }
        let typed = String(line.split(separator: " ").last ?? "")
        let low = Self.normal(typed)
        guard low.count > 2, low.allSatisfy(Self.alphabet.contains), count[low] == nil, !spelled(typed)
        else { return nil }

        var odds: [String: Double] = [:]
        let w = Array(low)
        func add(_ chars: [Character], _ weight: Double) {
            let word = String(chars)
            if count[word] != nil, word.first == low.first { odds[word] = max(odds[word] ?? 0, weight) }
        }
        for i in 0...w.count {
            let a = w[..<i], b = w[i...]
            if !b.isEmpty { add(Array(a + b.dropFirst()), 1) }            // an extra letter
            if b.count > 1 { add(Array(a + [w[i + 1], w[i]] + b.dropFirst(2)), 1) }  // swapped
            for c in Self.alphabet {
                add(Array(a + [c] + b), 1)                                // a missing one
                if !b.isEmpty {                                          // the wrong key
                    add(Array(a + [c] + b.dropFirst()), Self.neighbours[c]?.contains(w[i]) == true ? 1 : 0.03)
                }
            }
        }
        let scores = chances(history(line.dropLast(typed.count)), Array(odds.keys))
        let weighed = odds.map { ($0.key, $0.value * scores[$0.key]!) }
        guard let best = weighed.max(by: { $0.1 < $1.1 }),
              best.1 / weighed.reduce(0, { $0 + $1.1 }) >= 0.8 else { return nil }
        return shown(best.0, like: typed)
    }
}
