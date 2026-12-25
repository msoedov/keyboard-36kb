import AppKit

struct Hints {
    var context = ""
    var ghost: String?       // Tab
    var words: [String] = [] // ⌥1…⌥3
    var fix: String?         // ⌥Tab: replacement for the last finished word
    var isEmpty: Bool { ghost == nil && words.isEmpty && fix == nil }
}

/// A change to the text at the cursor.
struct TextEdit {
    var delete: Int
    var insert: String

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
                self.predictor = Predictor(model: model, rules: large ? .large : .small, words: words)
            } catch {
                NSLog("Keyboard36: cannot load the model: \(error)")
            }
        }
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
            } else if let predictor = self.predictor, !context.isEmpty {
                if context.hasSuffix(" ") { hints.fix = predictor.fix(context) }
                hints.ghost = predictor.suggestion(context)
                // keep "TOMO" + "rrow" in capitals
                let typed = Predictor.wordInProgress(context)
                if typed.count > 1, typed == typed.uppercased() { hints.ghost = hints.ghost?.uppercased() }
                hints.words = predictor.wordChoices(context)
            }
            DispatchQueue.main.async { done(hints) }
        }
    }
}
