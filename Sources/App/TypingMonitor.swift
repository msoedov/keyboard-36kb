import AppKit
import Carbon.HIToolbox

/// Watches typing in other apps through an event tap, keeps the line being typed, and edits it.
/// Nothing typed is stored or sent anywhere.
final class TypingMonitor {
    var enabled = true { didSet { if !enabled { reset(blind: false) } } }
    var autoFix: Bool {
        get { UserDefaults.standard.bool(forKey: "autoFix") }
        set { UserDefaults.standard.set(newValue, forKey: "autoFix") }
    }

    private static let mark: Int64 = 0x6B623336  // tags our own events
    private let panel = HintPanel()
    private var tap: CFMachPort?
    private var line = ""
    private var blind = false   // the cursor moved somewhere unknown: wait for a space
    private var hints = Hints()
    private var pendingFix: (word: String, fixed: String)?
    private var generation = 0
    private var cycle: TabCycle?  // set while repeated Tab goes through the choices
    private var tookTab = false   // the Tab now down was ours, so its repeats are too

    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, info in
                let monitor = Unmanaged<TypingMonitor>.fromOpaque(info!).takeUnretainedValue()
                return monitor.handle(type, event) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.moved() }
        return true
    }

    /// Returns true to swallow the event.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard enabled, event.getIntegerValueField(.eventSourceUserData) != Self.mark else { return false }
        // our own windows handle themselves; password fields are none of our business
        if NSApp.isActive || IsSecureEventInputEnabled() {
            reset(blind: true)
            return false
        }
        if type != .keyDown {
            moved()
            return false
        }

        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            moved()
            return false
        }
        let option = flags.contains(.maskAlternate)
        if code == kVK_Tab, event.getIntegerValueField(.keyboardEventAutorepeat) != 0, tookTab {
            holdTab()
            return true
        }
        if code == kVK_Tab { tookTab = false }
        if code == kVK_Tab, !option, !flags.contains(.maskShift), var next = cycle, line == Self.kept(next.current) {
            apply(next.advance(), rethink: false)
            cycle = next
            panel.show(next, at: FocusedField.caretRect())
            tookTab = true
            return true
        }
        cycle = nil
        let current = panel.isVisible && hints.context == line

        if code == kVK_Tab, !flags.contains(.maskShift) {
            if option, let edit = fixEdit() {
                pendingFix = nil
                apply(edit)
                return true
            }
            if !option, current, let edit = hints.tab {
                let next = TabCycle(hints)
                apply(edit, rethink: next == nil)
                if let next {
                    cycle = next
                    panel.show(next, at: FocusedField.caretRect())
                }
                tookTab = true
                return true
            }
            moved()
            return false
        }
        if option, current,
           let index = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3].firstIndex(of: code), index < hints.words.count {
            apply(.pick(hints.words[index], context: line))
            return true
        }

        switch code {
        case kVK_Escape:
            dismiss()  // and let the app have it too
        case kVK_Return, kVK_ANSI_KeypadEnter:
            reset(blind: false)
        case kVK_Delete:
            if option || line.isEmpty { moved() } else {
                line.removeLast()
                changed()
            }
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End, kVK_PageUp,
             kVK_PageDown, kVK_ForwardDelete:
            moved()
        default:
            var length = 0
            var units = [UniChar](repeating: 0, count: 8)
            event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &units)
            let text = String(utf16CodeUnits: units, count: length)
            guard !text.isEmpty, text.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else {
                return false
            }
            if blind {
                if text == " " { blind = false }
                return false
            }
            line = String((line + text).suffix(200))
            changed()
            if autoFix, text == " " { fixNow() }
        }
        return false
    }

    /// Tab held down: the one word just put in becomes two.
    private func holdTab() {
        guard let held = cycle, let phrase = held.phrase, line == Self.kept(held.current) else { return }
        cycle = nil  // once per press
        apply(TextEdit(from: held.current, to: phrase))
    }

    private func dismiss() {
        generation += 1
        hints = Hints()
        panel.hide()
    }

    private func reset(blind: Bool) {
        line = ""
        pendingFix = nil
        cycle = nil
        self.blind = blind
        dismiss()
    }

    /// The cursor went elsewhere. Ask the app what is before it, once it has caught up.
    private func moved() {
        reset(blind: true)
        let expected = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.generation == expected, self.blind,
                  let text = FocusedField.textBeforeCursor() else { return }
            self.line = text
            self.blind = false
        }
    }

    private func changed() {
        generation += 1
        let expected = generation
        if let pendingFix, !line.hasPrefix(pendingFix.fixed) { self.pendingFix = nil }
        Engine.shared.hints(for: line) { [weak self] found in
            guard let self, self.generation == expected else { return }
            var shown = found
            if let word = found.fix, !self.autoFix { self.pendingFix = (word, found.context) }
            shown.fix = self.autoFix ? nil : self.pendingFix?.word
            self.hints = shown
            self.panel.show(shown, at: FocusedField.caretRect())
        }
    }

    /// Fix on space; if more was typed while the model ran, the fix rewrites that too.
    private func fixNow() {
        let fixed = line
        Engine.shared.hints(for: fixed) { [weak self] found in
            guard let self, let word = found.fix,
                  let edit = TextEdit.fix(word, fixed: fixed, context: self.line) else { return }
            self.apply(edit)
        }
    }

    private func fixEdit() -> TextEdit? {
        guard panel.isVisible, let pendingFix else { return nil }
        return TextEdit.fix(pendingFix.word, fixed: pendingFix.fixed, context: line)
    }

    private static func kept(_ text: String) -> String { String(text.suffix(200)) }

    /// `rethink` is false while Tab cycles: the choices on show must not change under it.
    private func apply(_ edit: TextEdit, rethink: Bool = true) {
        let source = CGEventSource(stateID: .privateState)
        func post(_ code: Int, _ text: [UniChar]?) {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down)
                else { continue }
                event.flags = []
                if let text { event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
                event.setIntegerValueField(.eventSourceUserData, value: Self.mark)
                event.post(tap: .cgSessionEventTap)
            }
        }
        for _ in 0..<edit.delete { post(kVK_Delete, nil) }
        let units = Array(edit.insert.utf16)
        for start in stride(from: 0, to: units.count, by: 20) {
            post(0, Array(units[start..<min(start + 20, units.count)]))
        }
        line.removeLast(min(edit.delete, line.count))
        line = Self.kept(line + edit.insert)
        if rethink { changed() } else { generation += 1 }
    }
}
