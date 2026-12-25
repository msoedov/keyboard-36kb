import AppKit

/// The floating strip of hints by the cursor. It never takes focus or clicks.
final class HintPanel {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: true)
    private let label = NSTextField(labelWithString: "")

    var isVisible: Bool { panel.isVisible }

    init() {
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 8
        background.addSubview(label)
        panel.contentView = background
    }

    static func text(_ hints: Hints) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func add(_ key: String, _ value: String, _ color: NSColor) {
            if out.length > 0 { out.append(NSAttributedString(string: "    ")) }
            out.append(NSAttributedString(string: key + " ", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor]))
            out.append(NSAttributedString(string: value, attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: color]))
        }
        if let fix = hints.fix { add("⌥⇥", "fix → " + fix, .systemOrange) }
        if let ghost = hints.ghost {
            add("⇥", ghost.hasPrefix(" ") ? "␣" + ghost.dropFirst() : ghost, .controlAccentColor)
        }
        for (i, word) in hints.words.enumerated() {
            add(i == 0 && hints.ghost == nil && hints.tab != nil ? "⇥ ⌥1" : "⌥\(i + 1)", word, .labelColor)
        }
        if let phrase = hints.phrase { add("hold ⇥", phrase, .labelColor) }
        return out
    }

    func show(_ hints: Hints, at caret: NSRect?) {
        guard !hints.isEmpty else { return hide() }
        show(Self.text(hints), at: caret)
    }

    /// The choices Tab is going through, the one in place in bold.
    func show(_ cycle: TabCycle, at caret: NSRect?) {
        let out = NSMutableAttributedString(string: "⇥ ", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor])
        for (i, word) in cycle.labels.enumerated() {
            out.append(NSAttributedString(string: word + (i < cycle.lines.count - 1 ? "    " : ""), attributes: [
                .font: i == cycle.index ? NSFont.boldSystemFont(ofSize: 13) : NSFont.systemFont(ofSize: 13),
                .foregroundColor: i == cycle.index ? NSColor.controlAccentColor : .labelColor]))
        }
        show(out, at: caret)
    }

    private func show(_ text: NSAttributedString, at caret: NSRect?) {
        label.attributedStringValue = text
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 20, height: label.frame.height + 10)
        label.setFrameOrigin(NSPoint(x: 10, y: 5))

        let mouse = NSEvent.mouseLocation
        let anchor = caret?.origin ?? mouse
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main!
        let visible = screen.visibleFrame
        // under the cursor; bottom centre of the screen when the app does not say where it is
        var origin = caret.map { NSPoint(x: $0.minX, y: $0.minY - size.height - 4) }
            ?? NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 40)
        if let caret, origin.y < visible.minY { origin.y = caret.maxY + 4 }
        origin.x = max(visible.minX, min(origin.x, visible.maxX - size.width))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}
