import AppKit
import ApplicationServices

/// What the focused field of the front app tells us, where it tells us anything.
enum FocusedField {
    private static func element() -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &value) == .success
        else { return nil }
        return (value as! AXUIElement)
    }

    private static func selection(_ element: AXUIElement) -> CFRange? {
        var value: CFTypeRef?
        var range = CFRange()
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
              AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return range
    }

    /// The current line up to the cursor.
    static func textBeforeCursor() -> String? {
        guard let element = element(), let range = selection(element), range.length == 0 else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
              let text = value as? String, range.location <= (text as NSString).length else { return nil }
        let before = (text as NSString).substring(to: range.location)
        return String(before.split(separator: "\n", omittingEmptySubsequences: false).last!.suffix(200))
    }

    /// The cursor's rectangle in AppKit screen coordinates.
    static func caretRect() -> NSRect? {
        guard let element = element(), var range = selection(element) else { return nil }
        func bounds(_ r: inout CFRange) -> CGRect? {
            var value: CFTypeRef?
            var rect = CGRect.zero
            guard let axRange = AXValueCreate(.cfRange, &r),
                  AXUIElementCopyParameterizedAttributeValue(
                      element, kAXBoundsForRangeParameterizedAttribute as CFString, axRange, &value) == .success,
                  AXValueGetValue(value as! AXValue, .cgRect, &rect), rect.height > 0 else { return nil }
            return rect
        }
        var rect = bounds(&range)
        if rect == nil, range.location > 0 {
            var previous = CFRange(location: range.location - 1, length: 1)
            rect = bounds(&previous).map { CGRect(x: $0.maxX, y: $0.minY, width: 1, height: $0.height) }
        }
        guard let found = rect, let primary = NSScreen.screens.first else { return nil }
        // Accessibility counts from the top of the primary screen, AppKit from its bottom
        return NSRect(x: found.minX, y: primary.frame.height - found.maxY, width: found.width, height: found.height)
    }
}
