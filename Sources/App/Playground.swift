import AppKit

/// A text view that shows the suggestion as grey text after the cursor.
final class GhostTextView: NSTextView {
    var ghost: String? { didSet { needsDisplay = true } }
    var onKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let cursor = selectedRange()
        let text = string as NSString
        guard let ghost, cursor.length == 0, let window,
              cursor.location == text.length || text.character(at: cursor.location) == 10 else { return }
        let screen = firstRect(forCharacterRange: cursor, actualRange: nil)
        let at = convert(window.convertFromScreen(screen), from: nil)
        ghost.draw(at: NSPoint(x: at.minX, y: at.minY), withAttributes: [
            .font: font!, .foregroundColor: NSColor.placeholderTextColor])
    }
}

/// Try the hints without giving the app any permission.
final class Playground: NSObject, NSTextViewDelegate {
    private var window: NSWindow?
    private var textView: GhostTextView!
    private let chips = NSStackView()
    private var hints = Hints()

    func show() {
        if window == nil { build() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func build() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 360),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Keyboard36 Playground"
        window.isReleasedWhenClosed = false
        window.center()

        textView = GhostTextView(usingTextLayoutManager: false)
        textView.font = .systemFont(ofSize: 18)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        if #available(macOS 14.0, *) { textView.inlinePredictionType = .no }
        textView.delegate = self
        textView.onKey = { [weak self] in self?.key($0) ?? false }
        textView.autoresizingMask = [.width]
        textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = true

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = textView

        chips.spacing = 8
        chips.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let help = NSTextField(labelWithString:
            "Tab accepts the grey text · ⌥1–3 picks a word · ⌥Tab fixes a typo")
        help.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [scroll, chips, help])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        window.contentView = stack
        textView.frame = NSRect(origin: .zero, size: NSSize(width: 616, height: 260))
        window.setContentSize(NSSize(width: 640, height: 360))
        window.makeFirstResponder(textView)
        self.window = window
    }

    private var context: String {
        let before = (textView.string as NSString).substring(to: textView.selectedRange().location)
        return String(before.split(separator: "\n", omittingEmptySubsequences: false).last!.suffix(200))
    }

    func textViewDidChangeSelection(_ notification: Notification) { refresh() }
    func textDidChange(_ notification: Notification) { refresh() }

    private func refresh() {
        let asked = context
        textView.ghost = nil
        Engine.shared.hints(for: asked) { [weak self] found in
            guard let self, self.context == asked, self.textView.selectedRange().length == 0 else { return }
            self.hints = found
            self.textView.ghost = found.ghost
            self.showChips()
        }
    }

    private func showChips() {
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func chip(_ title: String, tag: Int) {
            let button = NSButton(title: title, target: self, action: #selector(clicked(_:)))
            button.tag = tag
            chips.addArrangedSubview(button)
        }
        if let fix = hints.fix { chip("⌥⇥  fix → \(fix)", tag: -2) }
        if let ghost = hints.ghost { chip("⇥  \(ghost)", tag: -1) }
        for (i, word) in hints.words.enumerated() { chip("⌥\(i + 1)  \(word)", tag: i) }
    }

    @objc private func clicked(_ sender: NSButton) { choose(sender.tag) }

    private func choose(_ tag: Int) {
        let now = context
        guard hints.context == now else { return }
        let edit: TextEdit?
        switch tag {
        case -2: edit = hints.fix.flatMap { .fix($0, fixed: now, context: now) }
        case -1: edit = hints.ghost.map { TextEdit(delete: 0, insert: $0) }
        default: edit = tag < hints.words.count ? .pick(hints.words[tag], context: now) : nil
        }
        guard let edit else { return }
        let cursor = textView.selectedRange().location
        let removed = (String(now.suffix(edit.delete)) as NSString).length
        textView.insertText(edit.insert, replacementRange: NSRange(location: cursor - removed, length: removed))
    }

    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 48 {  // Tab
            if flags == .option, hints.fix != nil, hints.context == context { choose(-2); return true }
            if flags.isEmpty, textView.ghost != nil, hints.context == context { choose(-1); return true }
        }
        if flags == .option, let index = [18, 19, 20].firstIndex(of: Int(event.keyCode)), index < hints.words.count {
            choose(index)
            return true
        }
        return false
    }
}
