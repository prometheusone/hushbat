// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import HushbatDictationCore
import HushbatDictationKit
import SwiftUI
import Testing
@testable import HushbatOpen

/// Renders the window and the panel to PNG files with sample state, for the README and for looking
/// at a layout change without granting permissions:
///
///     HUSHBAT_OPEN_SNAPSHOTS=/some/folder swift test --filter snapshots
@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["HUSHBAT_OPEN_SNAPSHOTS"] != nil))
func snapshots() throws {
    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["HUSHBAT_OPEN_SNAPSHOTS"]!, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = NSApplication.shared
    let name = "HushbatOpenSnapshots." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }

    let model = AppModel(defaults: defaults)
    model.settings.speech = .nemotron
    model.settings.finalText = .parakeetUltra
    model.microphoneAllowed = true
    model.accessibilityAllowed = true
    model.shortcutInstalled = true
    model.engine = .loaded
    model.modelFolder = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/LocalFlow/Models", isDirectory: true)
    model.models = [
        ModelRow(component: .whisper, totalBytes: 1_640_000_000, missingBytes: 1_640_000_000),
        ModelRow(component: .streaming, totalBytes: 626_000_000, missingBytes: 0, activity: .verified),
        ModelRow(component: .finalSpeech, totalBytes: 632_000_000, missingBytes: 0),
    ]
    model.last = LastDictation(text: "Move the review to Thursday and send the notes to the whole team before lunch.",
                               note: "Inserted into Notes.", pasted: true)
    try render(MainView(model: model), size: NSSize(width: 560, height: 960), to: folder.appending(path: "app.png"))

    model.engine = .missing(.whisper)
    model.settings.speech = .whisper
    model.microphoneAllowed = false
    model.accessibilityAllowed = false
    model.last = nil
    model.models[0].activity = .downloading(0.42)
    try render(MainView(model: model), size: NSSize(width: 560, height: 860), to: folder.appending(path: "app-setup.png"))

    model.bars = (0..<28).map { 0.25 + 0.6 * abs(sin(Double($0) * 0.9)) }
    model.overlay = .listening(text: "Move the review to Thursday and send the notes to the whole", handsFree: false)
    try render(OverlayView(model: model), size: OverlayView.canvas, to: folder.appending(path: "panel.png"))
    model.overlay = .notice(title: "Not pasted", detail: Overlay.own(InsertionFallbackReason.interactionChanged.message) + " Detected: a key press.")
    try render(OverlayView(model: model), size: OverlayView.canvas, to: folder.appending(path: "panel-notice.png"))
}

@MainActor private func render(_ view: some View, size: NSSize, to url: URL) throws {
    let host = NSHostingView(rootView: view)
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
}
