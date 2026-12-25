import Foundation

/// The keyboard's decision rules, ported from makes_sense/student/predict.py and rows.py.
final class Predictor {
    struct Rules {
        var slipRate = 0.01
        var farOdds = 0.03
        var fixAt: Double
        var minFixLetters = 2
        var listedWords: Bool

        static let small = Rules(fixAt: 0.9, listedWords: true)
        /// larger/s4-balanced/rules-tune-report.json
        static let large = Rules(fixAt: 0.7, listedWords: false)
    }

    private static let symbols: [Character] = Array(" '.,?!-0abcdefghijklmnopqrstuvwxyz")
    private static let firstSymbol = 9
    private static let ids = Dictionary(uniqueKeysWithValues: symbols.enumerated().map { ($1, $0 + firstSymbol) })
    private static let bos = 1, eos = 2, unknown = 8, space = 9, zero = 16
    private static let vocab = firstSymbol + symbols.count
    private static let maxAnswer = 16, maxListed = 32, maxWord = 16
    private static let windowFull = Model.context - 2 - maxWord, windowKept = 23

    private let model: Model
    private let rules: Rules
    private let words: [String]      // sorted
    private let known: Set<String>
    private let extra: [(low: String, word: String)]  // most used first
    private var state: Model.State

    init(model: Model, rules: Rules, words: [String], extra: [String] = []) {
        self.model = model
        self.rules = rules
        self.words = words.sorted()
        self.extra = extra.map { ($0.lowercased(), $0) }
        known = Set(words).union(self.extra.map(\.low))  // the extra dictionary's words are not typos
        state = model.start()
    }

    // MARK: text

    private static func isLetter(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c == "'") }
    private static func isWordPart(_ c: Character) -> Bool { c.isLetter || "'’ʼ".contains(c) }
    private static func isLetter(id: Int) -> Bool { id == 10 || (17..<vocab).contains(id) }
    private static func character(_ id: Int) -> Character { symbols[id - firstSymbol] }

    /// Typed text as the model reads it: no accents, lower case, digits as 0, runs of space as one.
    private static func encode(_ text: String) -> [Int] {
        var out: [Int] = []
        let plain = text.replacingOccurrences(of: "’", with: "'").decomposedStringWithCompatibilityMapping
            .folding(options: .diacriticInsensitive, locale: nil).lowercased()
        for c in plain {
            if c.isWhitespace {
                if out.last != space { out.append(space) }
            } else if c.isASCII, c.isNumber {
                out.append(zero)
            } else if c != "<", c != ">" {
                out.append(ids[c] ?? unknown)
            }
        }
        return out
    }

    private static func tail(_ text: Substring, _ room: Int) -> Substring {
        guard text.count > room else { return text }
        let cut = text.suffix(room)
        guard let space = cut.dropLast().firstIndex(of: " ") else { return cut }
        return cut[cut.index(after: space)...]
    }

    private static func window(_ text: Substring, _ room: Int) -> [Int] {
        text.count <= room - 1 ? [bos] + encode(String(text)) : encode(String(tail(text, room)))
    }

    /// What the keyboard reads of a line typed so far, in `room` symbols (rows.typed_window).
    private static func typedWindow(_ line: String, _ room: Int) -> [Int] {
        let text = line.filter { $0 != "<" && $0 != ">" }[...]
        var start = text.startIndex
        var at = text.startIndex
        while let space = text[at...].firstIndex(of: " ") {
            at = text.index(after: space)
            while at < text.endIndex, text[at] == " " { at = text.index(after: at) }
            let held = (start == text.startIndex ? 1 : 0) + encode(String(text[start..<at])).count
            if held > windowFull {
                let kept = tail(text[..<at], windowKept)
                start = kept.startIndex
            }
        }
        let held = (start == text.startIndex ? [bos] : []) + encode(String(text[start...]))
        return held.count <= room ? held : window(text, room)
    }

    /// The letters and apostrophes the line ends with, from the first letter.
    static func wordInProgress(_ context: String) -> String {
        let tail = String(context.reversed().prefix(while: isWordPart).reversed())
        return String(tail.drop { $0 == "'" || $0 == "’" })
    }

    private static func atSentenceStart(_ context: String) -> Bool {
        let before = context.trimmingCharacters(in: .whitespaces)
        guard let last = before.last else { return true }
        return context.hasSuffix(" ") && ".?!".contains(last)
    }

    // MARK: word list

    private func lowerBound(_ prefix: String) -> Int {
        var low = 0, high = words.count
        while low < high {
            let mid = (low + high) / 2
            if words[mid] < prefix { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func starts(_ prefix: String) -> Bool {
        let i = lowerBound(prefix)
        return i < words.count && words[i].hasPrefix(prefix)
    }

    /// The listed words that start with `prefix`, or nil when more than maxListed do.
    private func completions(_ prefix: String) -> [String]? {
        var out: [String] = []
        var i = lowerBound(prefix)
        while i < words.count, words[i].hasPrefix(prefix) {
            out.append(words[i])
            if out.count > Self.maxListed { return nil }
            i += 1
        }
        return out
    }

    // MARK: completion

    /// The text to offer after `context`, or nil for silence (complete_lm).
    func suggestion(_ context: String) -> String? {
        guard !Self.atSentenceStart(context) else { return nil }
        var word = Self.wordInProgress(context).lowercased()
        var listed = rules.listedWords && !word.isEmpty ? completions(word) : nil
        if listed?.isEmpty == true { return nil }
        let ids = Self.typedWindow(context, Model.context - 1 - Self.maxAnswer)
        var out: [Int] = []
        var text = "", best: String?
        var chance = 1.0, bestValue = 0.0
        while out.count < Self.maxAnswer {
            var probs = model.next(ids + out, &state)
            if let listed {
                var keep = [Bool](repeating: false, count: Self.vocab)
                if listed.contains(word) {
                    for id in keep.indices where !Self.isLetter(id: id) { keep[id] = true }
                }
                for w in listed where w.count > word.count && w.hasPrefix(word) {
                    if let id = Self.ids[w[w.index(w.startIndex, offsetBy: word.count)]] { keep[id] = true }
                }
                for id in probs.indices where !keep[id] { probs[id] = 0 }
                let total = probs.reduce(0, +)
                for id in probs.indices { probs[id] /= total }
            }
            let token = probs.indices.max { probs[$0] < probs[$1] }!
            // control symbols, end of text and digits end a suggestion
            if token < Self.firstSymbol || token == Self.zero { break }
            chance *= Double(probs[token])
            out.append(token)
            text.append(Self.character(token))
            let value = chance * Double(text.count - 1) - (1 - chance) * 2
            if value > bestValue { (best, bestValue) = (text, value) }
            if listed != nil, Self.isLetter(id: token) {
                word.append(Self.character(token))
            } else {
                listed = nil
            }
        }
        return best.map(Self.capitalizeI)
    }

    private static func capitalizeI(_ s: String) -> String {
        var parts = s.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        for i in parts.indices.dropFirst() where parts[i] == "i" || parts[i].hasPrefix("i'") {
            // the first part continues the word being typed; a later "i" is the pronoun
            if i < parts.count - 1 || parts[i] != "i" { parts[i] = "I" + parts[i].dropFirst() }
        }
        return parts.joined(separator: " ")
    }

    /// The likeliest whole words here, for picking by hand: the word in progress, or the next one.
    /// Not part of the keyboard's rules: a beam search over the same model, kept to listed words.
    func wordChoices(_ context: String, count: Int = 3) -> [String] {
        let model = modelChoices(context, count: count)
        let typed = Self.wordInProgress(context)
        let low = typed.lowercased()
        guard low.count >= 3 else { return model }
        let found = extra.lazy.filter { $0.low.hasPrefix(low) && $0.low != low }.prefix(2).map { entry in
            if entry.word.dropFirst().contains(where: \.isUppercase) { return entry.word }  // LLMSpec keeps its own
            if typed.count > 1, typed == typed.uppercased() { return entry.word.uppercased() }
            if typed.first!.isUppercase { return entry.word.prefix(1).uppercased() + entry.word.dropFirst() }
            return entry.word
        }
        // the model's best stays first; the extra words come before its weaker guesses
        var seen: Set<String> = []
        return Array((model.prefix(1) + found + model.dropFirst()).filter { seen.insert($0.lowercased()).inserted }
            .prefix(count))
    }

    private func modelChoices(_ context: String, count: Int) -> [String] {
        let typed = Self.wordInProgress(context)
        let low = typed.lowercased()
        // mid-token (after a digit or a mark) there is no word to offer
        if typed.isEmpty, let last = context.last, !last.isWhitespace { return [] }
        if !low.isEmpty, !starts(low) { return [] }
        let ids = Self.typedWindow(context, Model.context - 1 - Self.maxAnswer)

        struct Beam { var word: String; var out: [Int]; var logp: Float; var state: Model.State }
        var beams = [Beam(word: low, out: [], logp: 0, state: state)]
        var done: [String: Float] = [:]
        let width = max(6, count * 2)
        for _ in 0..<Self.maxAnswer where !beams.isEmpty {
            var grown: [Beam] = []
            for var beam in beams {
                let probs = model.next(ids + beam.out, &beam.state)
                if known.contains(beam.word), beam.word != low {
                    let ends = probs.indices.reduce(Float(0)) { Self.isLetter(id: $1) ? $0 : $0 + probs[$1] }
                    let score = beam.logp + log(max(ends, 1e-9))
                    done[beam.word] = max(done[beam.word] ?? -.infinity, score)
                }
                for id in probs.indices where Self.isLetter(id: id) {
                    let word = beam.word + String(Self.character(id))
                    guard starts(word) else { continue }
                    var next = beam
                    next.word = word
                    next.out.append(id)
                    next.logp += log(max(probs[id], 1e-9))
                    grown.append(next)
                }
            }
            beams = Array(grown.sorted { $0.logp > $1.logp }.prefix(width))
            // no beam can still beat the words already found
            let ranked = done.values.sorted(by: >)
            if ranked.count >= count, let first = beams.first, first.logp < ranked[count - 1] { break }
        }
        let sentenceStart = Self.atSentenceStart(String(context.dropLast(typed.count)))
        return done.sorted { $0.value > $1.value }.prefix(count).map { entry in
            var word = entry.key
            if word == "i" || word.hasPrefix("i'") { word = "I" + word.dropFirst() }
            if typed.count > 1, typed == typed.uppercased() { return word.uppercased() }
            if typed.first?.isUppercase == true || (typed.isEmpty && sentenceStart) {
                return word.prefix(1).uppercased() + word.dropFirst()
            }
            return word
        }
    }

    // MARK: typo fixing

    private static let neighbours: [Character: Set<Character>] = {
        var spots: [Character: (row: Int, x: Double)] = [:]
        for (row, (keys, shift)) in zip(["qwertyuiop", "asdfghjkl", "zxcvbnm"], [0.0, 0.25, 0.75]).enumerated() {
            for (column, key) in keys.enumerated() { spots[key] = (row, Double(column) + shift) }
        }
        return spots.mapValues { a in
            Set(spots.filter { abs($0.value.row - a.row) <= 1 && abs($0.value.x - a.x) <= 1.1 && $0.value != a }.keys)
        }
    }()

    private static func oneEdit(_ word: String) -> Set<String> {
        let w = Array(word), letters = Array("abcdefghijklmnopqrstuvwxyz'")
        var out: Set<String> = []
        for i in 0...w.count {
            let a = w[..<i], b = w[i...]
            if !b.isEmpty { out.insert(String(a + b.dropFirst())) }
            if b.count > 1 { out.insert(String(a + [w[i + 1], w[i]] + b.dropFirst(2))) }
            for c in letters {
                if !b.isEmpty { out.insert(String(a + [c] + b.dropFirst())) }
                out.insert(String(a + [c] + b))
            }
        }
        out.remove(word)
        return out
    }

    /// Whether the slip turning `meant` into `typed` is a likely one (edits.edit_kind).
    private static func likelySlip(_ meant: String, _ typed: String) -> Bool {
        let m = Array(meant), t = Array(typed)
        var at = 0
        while at < min(m.count, t.count), m[at] == t[at] { at += 1 }
        if m.count == t.count, at < m.count {
            if t[(at + 1)...] == m[(at + 1)...] { return neighbours[m[at]]?.contains(t[at]) == true }
            return true  // swapped
        }
        if t.count == m.count - 1 { return true }  // missing
        if at > 0, t[at] == t[at - 1] { return true }  // doubled
        let beside = (at > 0 ? [t[at - 1]] : []) + (at + 1 < t.count ? [t[at + 1]] : [])
        return beside.contains { neighbours[$0]?.contains(t[at]) == true }
    }

    private func logProbability(of tail: [Int], after ids: [Int]) -> Double {
        let full = Array((ids + tail).suffix(Model.context))
        let start = full.count - tail.count
        return tail.indices.reduce(0) { sum, i in
            sum + Double(log(max(model.next(Array(full[..<(start + i)]), &state)[tail[i]], 1e-30)))
        }
    }

    /// The word the last one of `context` is a slip of, or nil to leave it (fix_lm). `context` may end in a space.
    func fix(_ context: String) -> String? {
        var line = context[...]
        while line.last == " " { line = line.dropLast() }
        let typed = String(line.split(separator: " ", omittingEmptySubsequences: false).last ?? "")
        let low = typed.lowercased()
        guard !low.isEmpty, low.allSatisfy({ $0.isASCII && $0.isLetter }), !known.contains(low) else { return nil }
        let candidates = Self.oneEdit(low)
            .filter { known.contains($0) && $0.first == low.first && $0.count >= rules.minFixLetters }.sorted()
        guard !candidates.isEmpty else { return nil }
        let room = Model.context - 2 - max(low.count, candidates.map(\.count).max()!)
        let ids = Self.typedWindow(String(line.dropLast(typed.count)), room)

        let odds = { (word: String) in Self.likelySlip(word, low) ? 1 : self.rules.farOdds }
        let totalOdds = 5 + 2 * rules.farOdds
        var scores = [logProbability(of: Self.encode(low + " "), after: ids) + log1p(-rules.slipRate)]
        for word in candidates {
            scores.append(logProbability(of: Self.encode(word + " "), after: ids)
                          + log(rules.slipRate * odds(word) / totalOdds))
        }
        let top = scores.max()!
        let shares = scores.map { exp($0 - top) }
        let best = shares.indices.max { shares[$0] < shares[$1] }!
        guard best > 0, shares[best] / shares.reduce(0, +) >= rules.fixAt else { return nil }
        let word = candidates[best - 1]
        if typed.count > 1, typed == typed.uppercased() { return word.uppercased() }
        return typed.first?.isUppercase == true ? word.prefix(1).uppercased() + word.dropFirst() : word
    }
}
