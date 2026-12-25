import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let monitor = TypingMonitor()
    private let playground = Playground()
    private var listening = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Engine.shared.load()
        item.button?.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "Keyboard36")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        installMainMenu()

        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(prompt)
        connect()
        playground.show()
    }

    /// The event tap can only be made once Accessibility is allowed, so keep trying.
    private func connect() {
        listening = AXIsProcessTrusted() && monitor.start()
        if !listening {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.connect() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        playground.show()
        return false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector?, on: Bool = false) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
            entry.state = on ? .on : .off
        }
        if listening {
            add("Hints in all apps", #selector(toggleEnabled), on: monitor.enabled)
        } else {
            add("Allow Accessibility to get hints in all apps…", #selector(openSettings))
        }
        add("Fix typos automatically", #selector(toggleAutoFix), on: monitor.autoFix)
        add("Extra dictionary (tech, slang)", #selector(toggleExtra), on: Engine.shared.useExtraDictionary)
        menu.addItem(.separator())
        add("Larger model (3.55M, better hints)", #selector(useLarge), on: Engine.shared.useLargeModel)
        add("Keyboard model (36 KB)", #selector(useSmall), on: !Engine.shared.useLargeModel)
        menu.addItem(.separator())
        add("Open Playground", #selector(openPlayground))
        menu.addItem(withTitle: "Quit Keyboard36", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func toggleEnabled() { monitor.enabled.toggle() }
    @objc private func toggleAutoFix() { monitor.autoFix.toggle() }
    @objc private func toggleExtra() { Engine.shared.useExtraDictionary.toggle() }
    @objc private func useLarge() { Engine.shared.useLargeModel = true }
    @objc private func useSmall() { Engine.shared.useLargeModel = false }
    @objc private func openPlayground() { playground.show() }
    @objc private func openSettings() {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// Without it the playground has no ⌘C, ⌘V, ⌘Z.
    private func installMainMenu() {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "Quit Keyboard36", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"),
                                     ("Copy", #selector(NSText.copy(_:)), "c"),
                                     ("Paste", #selector(NSText.paste(_:)), "v"),
                                     ("Select All", #selector(NSText.selectAll(_:)), "a"),
                                     ("Close", #selector(NSWindow.performClose(_:)), "w")] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        for submenu in [app, edit] {
            main.addItem(withTitle: submenu.title, action: nil, keyEquivalent: "").submenu = submenu
        }
        NSApp.mainMenu = main
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
