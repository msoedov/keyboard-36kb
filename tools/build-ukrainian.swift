// Makes Models/uk from a word frequency list and a sentence corpus.
// usage: build-ukrainian <uk_50k.txt> <ukr_sentences.tsv> <out dir> [sentences to hold out]
import AppKit

let args = CommandLine.arguments
let alphabet = Set("абвгґдеєжзиіїйклмнопрстуфхцчшщьюя'")
func normal(_ s: String) -> String {
    s.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "ʼ", with: "'")
}
func spelled(_ w: String) -> Bool {
    NSSpellChecker.shared.checkSpelling(of: w, startingAt: 0, language: "uk", wrap: false,
                                        inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
}

// sentences, cut at punctuation into runs of words
var sentences = try String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n")
    .compactMap { $0.split(separator: "\t").last.map { normal(String($0)) } }
let held = args.count > 4 ? Int(args[4])! : 0
sentences = sentences.enumerated().filter { held == 0 || $0.offset % (sentences.count / held) != 0 }.map(\.element)
let runs: [[String]] = sentences.flatMap { sentence in
    sentence.split { ".,!?;:…()«»\"—–".contains($0) }
        .map { $0.split(separator: " ").map(String.init) }
}

// names: words that are nearly always capitalised in the middle of a run
var seen: [String: (capital: Int, all: Int)] = [:]
for run in runs {
    for word in run.dropFirst() {
        var entry = seen[word.lowercased()] ?? (0, 0)
        entry.all += 1
        if word.first!.isUppercase { entry.capital += 1 }
        seen[word.lowercased()] = entry
    }
}
let names = Set(seen.filter { $0.value.all >= 3 && $0.value.capital * 10 > $0.value.all * 8 }.keys)

var counts: [String: Int] = [:]
for line in try String(contentsOfFile: args[1], encoding: .utf8).split(separator: "\n") {
    let parts = line.split(separator: " ")
    guard parts.count == 2, let n = Int(parts[1]) else { continue }
    let word = normal(String(parts[0]))
    if word.allSatisfy(alphabet.contains), spelled(word) || spelled(word.capitalized) { counts[word] = n }
}

// the list drops apostrophes and lacks many forms: add the sentences' words, weighed to the list's size
var corpus: [String: Int] = [:]
for run in runs {
    for raw in run { corpus[raw.lowercased(), default: 0] += 1 }
}
let scale = max(1, counts.values.reduce(0, +) / corpus.values.reduce(0, +))
for (word, n) in corpus where n >= 2 && word.allSatisfy(alphabet.contains) {
    if counts[word] != nil || spelled(word) || spelled(word.capitalized) {
        counts[word] = max(counts[word] ?? 0, n * scale)
    }
}

// "" stands for the start of a run
var follows: [String: [String: Int]] = [:]
for run in runs {
    var before = ["", ""]
    for raw in run {
        let word = raw.lowercased()
        // a corpus name (Tatoeba is full of Tom) predicts nothing and is never predicted
        if counts[word] != nil, !names.contains(word) {
            if !before[1].isEmpty {
                follows[before[1], default: [:]][word, default: 0] += 1
                if !before[0].isEmpty { follows[before[0] + " " + before[1], default: [:]][word, default: 0] += 1 }
            } else {
                follows["", default: [:]][word, default: 0] += 1
            }
        }
        before = [before[1], counts[word] != nil && !names.contains(word) ? word : ""]
    }
}

let out = URL(fileURLWithPath: args[3])
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
    .map { "\(names.contains($0.key) ? $0.key.capitalized : $0.key)\t\($0.value)" }.joined(separator: "\n")
    .write(to: out.appendingPathComponent("words.tsv"), atomically: true, encoding: .utf8)
try follows.compactMap { key, next -> String? in
    let total = next.values.reduce(0, +)
    let kept = next.filter { $0.value >= 2 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(24)
    return kept.isEmpty ? nil : "\(key)\t\(total)\t" + kept.map { "\($0.key):\($0.value)" }.joined(separator: " ")
}.sorted().joined(separator: "\n")
    .write(to: out.appendingPathComponent("ngrams.tsv"), atomically: true, encoding: .utf8)
print("\(counts.count) words, \(follows.count) contexts, \(sentences.count) sentences")
