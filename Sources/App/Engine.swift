import AppKit

struct Hints {
    var context = ""
    var ghost: String?       // Tab
    var words: [String] = [] // ⌥1…⌥3
    var phrase: String?      // hold Tab: two words, from the start of the one being typed
    var fix: String?         // ⌥Tab: replacement for the last finished word
    var phraseEdit: TextEdit? { phrase.map { .pick($0, context: context) } }

    var isEmpty: Bool { ghost == nil && words.isEmpty && fix == nil }

    /// What Tab does: the suggestion, or else the first word while one is being typed.
    /// Between words Tab stays the app's own unless there is a suggestion.
    var tab: TextEdit? {
        if let ghost { return TextEdit(delete: 0, insert: ghost) }
        guard !Predictor.wordInProgress(context).isEmpty, let word = words.first else { return nil }
        return .pick(word, context: context)
    }
}

/// A change to the text at the cursor.
struct TextEdit {
    var delete: Int
    var insert: String

    init(delete: Int, insert: String) {
        self.delete = delete
        self.insert = insert
    }

    init(from old: String, to new: String) {
        let same = zip(old, new).prefix { $0 == $1 }.count
        self.init(delete: old.count - same, insert: String(new.dropFirst(same)))
    }

    func applied(to text: String) -> String { String(text.dropLast(delete)) + insert }

    /// Completes (or re-cases) the word in progress to `word`, then a space.
    static func pick(_ word: String, context: String) -> TextEdit {
        let typed = Predictor.wordInProgress(context)
        return word.hasPrefix(typed)
            ? TextEdit(delete: 0, insert: String(word.dropFirst(typed.count)) + " ")
            : TextEdit(delete: typed.count, insert: word + " ")
    }

    /// Replaces the last word of `fixed`, keeping whatever `context` has after it.
    static func fix(_ word: String, fixed: String, context: String) -> TextEdit? {
        guard context.hasPrefix(fixed) else { return nil }
        let line = fixed.reversed().drop { $0 == " " }
        let old = line.prefix { $0 != " " }.count
        let after = String(context.suffix(context.count - line.count))
        return TextEdit(delete: old + after.count, insert: word + after)
    }
}

/// Repeated Tab: the line goes through each choice in turn, then back to what was typed.
struct TabCycle {
    let base: String
    let lines: [String]   // the line with each choice applied, then `base`
    let phrase: String?   // the line with two words, for Tab held down
    var index = 0
    var current: String { lines[index] }

    init?(_ hints: Hints) {
        guard let first = hints.tab else { return nil }
        base = hints.context
        phrase = hints.phraseEdit?.applied(to: hints.context)
        let edits = [first] + hints.words.map { TextEdit.pick($0, context: hints.context) }
        var seen: Set<String> = [base.trimmingCharacters(in: .whitespaces)]
        lines = edits.map { $0.applied(to: hints.context) }
            .filter { seen.insert($0.trimmingCharacters(in: .whitespaces)).inserted } + [base]
        if lines.count < 2 { return nil }
    }

    /// Moves to the next choice and returns the edit that gets there.
    mutating func advance() -> TextEdit {
        let old = current
        index = (index + 1) % lines.count
        return TextEdit(from: old, to: current)
    }

    /// The choices as words, for showing.
    var labels: [String] {
        let start = base.count - Predictor.wordInProgress(base).count
        return lines.map {
            let word = String($0.dropFirst(start)).trimmingCharacters(in: .whitespaces)
            return word.isEmpty || $0 == base ? "↩ " + word : word
        }
    }
}

/// The predictor on its own queue.
final class Engine {
    static let shared = Engine()
    private let queue = DispatchQueue(label: "predictor", qos: .userInteractive)
    private var predictor: Predictor?
    private var ukrainian: Ukrainian?

    var useLargeModel: Bool {
        get { UserDefaults.standard.object(forKey: "large") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "large"); load() }
    }

    var useExtraDictionary: Bool {
        get { UserDefaults.standard.object(forKey: "extraDictionary") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "extraDictionary"); load() }
    }

    func load() {
        let large = useLargeModel
        queue.async {
            if self.ukrainian == nil {
                do {
                    self.ukrainian = try Ukrainian(
                        directory: Bundle.main.resourceURL!.appendingPathComponent("uk"), spelled: Self.spelled)
                } catch {
                    NSLog("Keyboard36: cannot load Ukrainian: \(error)")
                }
            }
            do {
                let resources = Bundle.main.resourceURL!
                let words = try String(contentsOf: resources.appendingPathComponent("words.txt"), encoding: .utf8)
                    .split(whereSeparator: \.isNewline).map(String.init)
                let model = try Model(directory: resources.appendingPathComponent(large ? "s4" : "s0"))
                let extra = self.useExtraDictionary
                    ? try String(contentsOf: resources.appendingPathComponent("extra-dictionary.txt"), encoding: .utf8)
                        .split(whereSeparator: \.isNewline).map(String.init)
                    : []
                self.predictor = Predictor(model: model, rules: large ? .large : .small, words: words, extra: extra)
            } catch {
                NSLog("Keyboard36: cannot load the model: \(error)")
            }
        }
    }

    /// Two words: the suggestion's own when it runs that far, else the first choice and the likeliest after it.
    private static func phrase(_ hints: Hints, next: (String) -> String?) -> String? {
        let start = hints.context.count - Predictor.wordInProgress(hints.context).count
        if let ghost = hints.ghost {
            let words = (hints.context + ghost).dropFirst(start).split(separator: " ")
            // a third word, or a space after the second, shows the second is whole
            if words.count > 2 || (words.count == 2 && ghost.hasSuffix(" ")) {
                return words.prefix(2).joined(separator: " ")
            }
        }
        guard let first = hints.words.first,
              let second = next(TextEdit.pick(first, context: hints.context).applied(to: hints.context)) else { return nil }
        return first + " " + second
    }

    /// The system's Ukrainian dictionary. The spell checker belongs to the main thread.
    private static func spelled(_ word: String) -> Bool {
        DispatchQueue.main.sync {
            NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: "uk", wrap: false,
                                                inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }

    /// `done` runs on the main queue.
    func hints(for context: String, done: @escaping (Hints) -> Void) {
        queue.async {
            var hints = Hints(context: context)
            if let ukrainian = self.ukrainian, Ukrainian.handles(context) {
                if context.hasSuffix(" ") { hints.fix = ukrainian.fix(context) }
                (hints.ghost, hints.words) = ukrainian.hints(context)
                hints.phrase = Self.phrase(hints) { ukrainian.hints($0).words.first }
            } else if let predictor = self.predictor, !context.isEmpty {
                if context.hasSuffix(" ") { hints.fix = predictor.fix(context) }
                hints.ghost = predictor.suggestion(context)
                // keep "TOMO" + "rrow" in capitals
                let typed = Predictor.wordInProgress(context)
                if typed.count > 1, typed == typed.uppercased() { hints.ghost = hints.ghost?.uppercased() }
                hints.words = predictor.wordChoices(context)
                hints.phrase = Self.phrase(hints) { predictor.wordChoices($0, count: 1).first }
            }
            DispatchQueue.main.async { done(hints) }
        }
    }
}
