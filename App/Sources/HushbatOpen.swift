// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

@main
enum HushbatOpen {
    static let hushbatLine = "Meetings, notes, memory and agent tools: download Hushbat"
    static let hushbatURL = URL(string: "https://hushbat.com")!

    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// A menu-bar item, one window and the floating panel around one `AppModel`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = AppModel()
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var overlay: OverlayPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = Self.mainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        let overlay = OverlayPanel(model: model)
        self.overlay = overlay
        model.onOverlayChange = { [weak self] content in
            overlay.update(content)
            self?.refreshIcon()
        }
        model.showWindow = { [weak self] in self?.showWindow() }
        model.start()
        refreshIcon()
        // With everything in place the app stays in the menu bar; otherwise it shows what is missing.
        if !(model.readiness.isReady || model.readiness == .modelLoading) { showWindow() }
        Task {
            // The icon follows readiness, which changes when a permission is granted or a model loads.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                refreshIcon()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) { model.stop() }

    private func refreshIcon() {
        let name = model.isDictating ? "mic.fill" : model.readiness.isReady ? "waveform" : "waveform.slash"
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Hushbat Open")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }

    @objc private func showWindow() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: MainView(model: model)))
            window.title = "Hushbat Open"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            // Tall enough for the whole page where the screen allows it.
            let room = (NSScreen.main?.visibleFrame.height ?? 800) - 80
            window.setContentSize(NSSize(width: 560, height: min(900, room)))
            window.contentMinSize = NSSize(width: 560, height: 420)
            window.contentMaxSize = NSSize(width: 560, height: 2_000)
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let readiness = model.readiness
        let status = NSMenuItem(title: readiness.isReady ? model.settings.instruction : readiness.title, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        menu.addItem(item("Open Hushbat Open…", #selector(showWindow)))
        let copy = item("Copy Last Dictation", #selector(copyLast))
        copy.isEnabled = model.last != nil
        menu.addItem(copy)
        if model.clipboardWaiting {
            menu.addItem(item("Restore Previous Clipboard", #selector(restoreClipboard)))
            menu.addItem(item("Discard Saved Clipboard", #selector(discardClipboard)))
        }
        menu.addItem(.separator())
        menu.addItem(item(HushbatOpen.hushbatLine, #selector(openHushbat)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Hushbat Open", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func copyLast() { model.copyLast() }
    @objc private func restoreClipboard() { model.restoreClipboard() }
    @objc private func discardClipboard() { model.discardSavedClipboard() }
    @objc private func openHushbat() { NSWorkspace.shared.open(HushbatOpen.hushbatURL) }

    /// An app without a Dock icon still needs a main menu, or ⌘C, ⌘W and ⌘Q do nothing in its window.
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(NSMenuItem(title: "Quit Hushbat Open", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        for submenu in [app, edit, window] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        return main
    }
}
