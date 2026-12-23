// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import ApplicationServices
import AVFoundation
import HushbatDictationCore
import HushbatDictationKit
import Observation

/// The host code the packages leave to an app: it asks for the two permissions, installs and loads
/// the speech models, and wires one dictation from the shortcut to the paste.
@MainActor @Observable
final class AppModel {
    var settings: Settings
    var microphoneAllowed = false
    var accessibilityAllowed = false
    var shortcutInstalled = false
    var engine: EngineState = .loading
    var models: [ModelRow] = []
    var devices: [AudioInputDevice] = []
    var overlay: Overlay?
    /// Waveform bar heights from 0 to 1, newest last.
    var bars: [Double] = []
    var last: LastDictation?
    /// A clipboard that could not be put back after a paste; nothing is pasted until it is settled.
    var clipboardWaiting = false
    var hushbatRunning = false
    var storeProblem: String?
    var modelFolder: URL?

    @ObservationIgnored var onOverlayChange: (Overlay?) -> Void = { _ in }
    @ObservationIgnored var showWindow: () -> Void = {}

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keys = GlobalShortcut()
    @ObservationIgnored private let audio = AudioCapture()
    @ObservationIgnored private let speech = SpeechRecognition()
    @ObservationIgnored private var store: ModelStore?
    @ObservationIgnored private var lifecycle = DictationLifecycle()
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var reloadWhenIdle = false
    @ObservationIgnored private var modelTasks: [ModelStore.Component: Task<Void, Never>] = [:]
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var watchTasks: [Task<Void, Never>] = []

    /// What one dictation holds besides its lifecycle state.
    private struct Session {
        let id: UUID
        let origin: FocusOrigin?
        var run: Task<Void, Never>?
        var stop: Task<CaptureStopResult, Never>?
        var destination: Destination?
        var shown = ""
        var handsFree = false
    }

    /// The paste destination, frozen at release.
    private struct Destination {
        let baseline: UInt64
        let capture: Task<FocusSnapshot.Capture, Never>
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        settings = Settings(defaults: defaults)
    }

    var readiness: Readiness {
        .resolve(microphone: microphoneAllowed, accessibility: accessibilityAllowed, shortcut: shortcutInstalled, engine: engine)
    }

    var isDictating: Bool { lifecycle.state.sessionID != nil }

    // MARK: Start

    func start() {
        do {
            let store = try ModelStore()
            self.store = store
            modelFolder = store.root
        } catch {
            storeProblem = error.localizedDescription
            engine = .failed(error.localizedDescription)
        }
        refreshModels()
        if !settings.recognizerChosen {
            let installed = Set(models.filter(\.installed).compactMap { row -> SpeechEngine? in
                row.component == .streaming ? .nemotron : row.component == .whisper ? .whisper : nil
            })
            let suggested = LocalModelPreset.recommended(for: DeviceProbe.current(), language: nil)?.speech ?? .nemotron
            settings.speech = Settings.firstRecognizer(installed: installed, suggested: suggested)
        }
        keys.configuration = settings.activation
        keys.onPress = { [weak self] in self?.press() ?? .passed }
        keys.onReleaseAt = { [weak self] time in self?.release(at: time) }
        keys.onCancel = { [weak self] in self?.cancel() ?? false }
        keys.onMouseModeChanged = { [weak self] mode in self?.handsFreeChanged(mode == .handsFree) }
        keys.onSecureInputRefusal = { [weak self] title, detail in
            guard let self, !self.isDictating else { return }
            self.notify(Overlay.own(title), Overlay.own(detail))
        }
        refreshPermissions()
        refreshDevices()
        reload()
        watchTasks = [
            Task { [weak self] in
                // macOS posts no notice when Accessibility is granted, so the app looks.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    self?.refreshPermissions()
                }
            },
            Task { [weak self] in
                for await _ in AudioInputDevice.changes() { self?.refreshDevices() }
            },
        ]
    }

    func stop() {
        watchTasks.forEach { $0.cancel() }
        _ = cancel(.quitting)
        keys.stop()
    }

    // MARK: Permissions

    func refreshPermissions() {
        // Called every second: a value is written only when it changed, so the views stay still.
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let accessibility = AXIsProcessTrusted()
        let shortcut = keys.install()
        let hushbat = NSWorkspace.shared.runningApplications.contains { $0.localizedName == "Hushbat" }
        if microphoneAllowed != microphone { microphoneAllowed = microphone }
        if accessibilityAllowed != accessibility { accessibilityAllowed = accessibility }
        if shortcutInstalled != shortcut { shortcutInstalled = shortcut }
        if hushbatRunning != hushbat { hushbatRunning = hushbat }
    }

    func requestMicrophone() {
        Task {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .notDetermined: _ = await AVCaptureDevice.requestAccess(for: .audio)
            case .denied, .restricted:
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
            default: break
            }
            refreshPermissions()
        }
    }

    func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        refreshPermissions()
    }

    // MARK: Settings

    func change(_ edit: (inout Settings) -> Void) {
        let before = settings
        edit(&settings)
        guard settings != before else { return }
        settings.save(in: defaults)
        keys.configuration = settings.activation
        if settings.speech != before.speech || settings.wantsFinalModel != before.wantsFinalModel { reload() }
    }

    func chooseRecognizer(_ engine: SpeechEngine) {
        change { $0.speech = engine; $0.recognizerChosen = true }
    }

    /// Parakeet Ultra runs only behind the streaming recognizer, so turning it on selects that one too.
    func useFinalModel(_ on: Bool) {
        change {
            $0.finalText = on ? .parakeetUltra : .live
            if on { $0.speech = .nemotron }
            $0.recognizerChosen = true
        }
    }

    private func refreshDevices() {
        Task { devices = (try? await audio.availableDevices()) ?? [] }
    }

    // MARK: Models

    private func refreshModels() {
        guard let store else { return }
        let inventory = store.inventory()
        models = ModelStore.Component.speech.compactMap { component in
            guard let row = inventory[component] else { return nil }
            let activity = models.first { $0.component == component }?.activity ?? .idle
            return ModelRow(component: component, totalBytes: row.totalBytes, missingBytes: row.missingBytes, activity: activity)
        }
    }

    private func set(_ activity: ModelRow.Activity, for component: ModelStore.Component) {
        guard let index = models.firstIndex(where: { $0.component == component }) else { return }
        models[index].activity = activity
    }

    /// The only place this app downloads anything, and only after the person pressed Download.
    func install(_ component: ModelStore.Component) {
        guard let store, modelTasks[component] == nil else { return }
        set(.checking(0), for: component)
        modelTasks[component] = Task {
            do {
                try await store.install(component: component) { fraction, step in
                    self.set(step == .checking ? .checking(fraction) : .downloading(fraction), for: component)
                }
                set(.verified, for: component)
            } catch {
                // A cancelled download ends with a URL error, so the task is asked, not the error.
                set(Task.isCancelled ? .idle : .failed(error.localizedDescription), for: component)
            }
            finishModelTask(component, filesChanged: true)
        }
    }

    func verify(_ component: ModelStore.Component) {
        guard let store, modelTasks[component] == nil else { return }
        set(.verifying, for: component)
        modelTasks[component] = Task {
            let check = Task.detached { try store.verify(component: component) }
            let result = await withTaskCancellationHandler { await check.result } onCancel: { check.cancel() }
            switch result {
            case .success: set(.verified, for: component)
            case .failure(is CancellationError): set(.idle, for: component)
            case .failure(let error): set(.failed(error.localizedDescription), for: component)
            }
            finishModelTask(component, filesChanged: false)
        }
    }

    func cancelModelTask(_ component: ModelStore.Component) {
        modelTasks[component]?.cancel()
    }

    private func finishModelTask(_ component: ModelStore.Component, filesChanged: Bool) {
        modelTasks[component] = nil
        refreshModels()
        // Load again only when the model that just arrived is one the selection was waiting for.
        guard filesChanged else { return }
        let waiting: Bool = switch engine {
        case .missing, .failed: component == settings.liveComponent
        case .loading, .loaded: false
        }
        if waiting || (component == .finalSpeech && settings.wantsFinalModel) { reload() }
    }

    func showModelFolder() {
        guard let modelFolder else { return }
        try? FileManager.default.createDirectory(at: modelFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(modelFolder)
    }

    /// Loads what the settings select from the hash-checked folder. Nothing is downloaded here.
    private func reload() {
        guard let store else { return }
        guard !isDictating else { reloadWhenIdle = true; return }
        reloadWhenIdle = false
        loadGeneration += 1
        let generation = loadGeneration
        let previous = loadTask
        previous?.cancel()
        lifecycle = DictationLifecycle()
        let settings = self.settings
        guard store.filesPresent(component: settings.liveComponent) else {
            engine = .missing(settings.liveComponent)
            // A cancelled load can still be running; the next one waits for it.
            loadTask = previous
            return
        }
        lifecycle.beginLoading()
        engine = .loading
        loadTask = Task {
            await previous?.value
            guard generation == loadGeneration else { return }
            var failure: String?
            do {
                try await speech.load(store: store, only: settings.speech, finalTextModel: settings.finalText,
                                      includeLanguageModel: false)
            } catch {
                failure = error.localizedDescription
            }
            guard generation == loadGeneration else { return }
            lifecycle.finishLoading(success: failure == nil)
            engine = failure.map(EngineState.failed) ?? .loaded
            loadTask = nil
        }
    }

    // MARK: One dictation

    private func press() -> GlobalShortcut.PressAnswer {
        guard lifecycle.state == .ready else {
            // A press while a dictation runs belongs to that dictation; anything else gets a
            // reason, and the press is then kept from the app in front.
            guard !isDictating, !readiness.isReady else { return .passed }
            notify(readiness.title, readiness.detail(instruction: settings.instruction))
            return .refused
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            notify("Allow the microphone", "Open Hushbat Open from the menu bar and allow it there.")
            showWindow()
            return .passed
        }
        guard let id = lifecycle.start() else { return .passed }
        noticeTask?.cancel()
        let origin = FocusSnapshot.Application.current().map(FocusOrigin.init)
        if let origin { Task { await origin.rememberWindow() } }
        bars = []
        session = Session(id: id, origin: origin, run: Task { await run(id) })
        show(.listening(text: "", handsFree: false))
        return .started
    }

    private func release(at hostTime: UInt64?) {
        guard var session, lifecycle.beginFinishingCapture(session.id) else { return }
        let id = session.id
        // The destination is frozen here. Typing or a focus change after this cannot retarget the paste.
        let application = FocusSnapshot.Application.current()
        let interaction = FocusSnapshot.InteractionGuard(revision: keys.interactionRevision,
                                                         currentRevision: { [keys] in keys.interactionRevision })
        let origin = session.origin
        session.destination = Destination(baseline: interaction.revision, capture: Task {
            await FocusSnapshot.capture(application: application, returningTo: origin, interaction: interaction)
        })
        keys.recordingEnded()
        session.stop = Task {
            let result = await audio.stop(sessionID: id, atHostTime: hostTime)
            if lifecycle.state == .finishingCapture(id) { lifecycle.stopRecording(id) }
            return result
        }
        self.session = session
        show(.writing)
    }

    @discardableResult
    private func cancel(_ interruption: DictationInterruption = .discarded) -> Bool {
        guard let session, lifecycle.state != .cancelling(session.id) else { return false }
        lifecycle.cancel(interruption)
        keys.recordingEnded()
        session.run?.cancel()
        session.destination?.capture.cancel()
        Task { await audio.cancel(sessionID: session.id) }
        show(nil)
        return true
    }

    private func handsFreeChanged(_ on: Bool) {
        guard var session, session.handsFree != on else { return }
        session.handsFree = on
        self.session = session
        if case .listening(let text, _) = overlay { show(.listening(text: text, handsFree: on)) }
    }

    private func showPartial(_ text: String, for id: UUID) {
        guard lifecycle.state == .recording(id), var session, session.id == id else { return }
        session.shown = text
        self.session = session
        show(.listening(text: text, handsFree: session.handsFree))
    }

    private func run(_ id: UUID) async {
        let settings = self.settings
        var notice: (title: String, detail: String)?
        do {
            // A release that arrived before this task started must not open the microphone.
            guard lifecycle.state == .preparing(id) else { throw CancellationError() }
            let buffer = try await audio.start(sessionID: id, selection: settings.microphone)
            guard lifecycle.beginRecording(id) else {
                await audio.cancel(sessionID: id)
                throw CancellationError()
            }
            let device = await audio.diagnostics(for: id)?.deviceName ?? "the microphone"
            let meter = Task {
                var cursor = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(40))
                    let new = buffer.peaks(from: cursor, window: WaveformScale.window)
                    cursor = new.end
                    bars = Array((bars + new.peaks.map(WaveformScale.height)).suffix(28))
                }
            }
            defer { meter.cancel() }
            let live = try await speech.transcribeLive(buffer, using: settings.speech) { [weak self] text in
                await self?.showPartial(text, for: id)
            }
            try Task.checkCancellation()
            // The buffer ends by itself after five minutes or when the microphone goes away.
            if lifecycle.state == .recording(id) { release(at: nil) }
            let stopped: CaptureStopResult?
            if let stop = session?.stop { stopped = await stop.value } else { stopped = await audio.stopResult(for: id) }
            try Task.checkCancellation()
            if lifecycle.state == .finishingCapture(id) { lifecycle.stopRecording(id) }
            guard lifecycle.state == .transcribing(id) else { throw CancellationError() }
            var captureProblem: String?
            switch stopped {
            case .complete: break
            case .incomplete(let reason): captureProblem = reason.message
            case .cancelled: throw CancellationError()
            case nil: captureProblem = "The end of the recording could not be confirmed."
            }
            var finalPass: DictationText.FinalPass?
            let finalReady = await speech.finalSpeechReadiness.isReady
            // Escape while that was read threw this dictation away.
            try Task.checkCancellation()
            guard lifecycle.state == .transcribing(id) else { throw CancellationError() }
            if FinalTextPlan.resolve(engine: settings.speech, setting: settings.finalText, finalModelReady: finalReady) == .parakeetUltra,
               buffer.status().hasSpeech {
                do { finalPass = .text(try await speech.transcribeFinal(buffer.snapshot().samples)) }
                catch is CancellationError { throw CancellationError() }
                catch { finalPass = .failed(reason: error.localizedDescription) }
                try Task.checkCancellation()
                guard lifecycle.state == .transcribing(id) else { throw CancellationError() }
            }
            switch DictationText.choose(live: live, shown: session?.shown ?? "", final: finalPass, recognizer: settings.speech) {
            case .noSpeech:
                notice = captureProblem.map { ("Dictation stopped", $0) } ?? ("No speech", "Nothing was heard on \(device).")
            case .text(let heard, _):
                let text = TextPolicy.normalized(heard)
                if let captureProblem {
                    // An incomplete recording is never pasted by itself: the person reads it first.
                    last = LastDictation(text: text, note: captureProblem, pasted: false)
                    notice = ("Not pasted", captureProblem + " The text waits under Copy Last Dictation in the menu bar.")
                    break
                }
                let target: FocusSnapshot.Capture
                if let destination = session?.destination { target = await destination.capture.value }
                else { target = .unavailable(.noDestination) }
                try Task.checkCancellation()
                guard lifecycle.beginInsertion(id) else { throw CancellationError() }
                let outcome = await TextInsertion.insert(text, into: target)
                // Escape during the paste threw this dictation away.
                guard lifecycle.state == .inserting(id) else { throw CancellationError() }
                switch outcome {
                case .inserted:
                    last = LastDictation(text: text, note: Overlay.own(outcome.message), pasted: true)
                case .manual(let reason):
                    var why = Overlay.own(reason.message)
                    if reason == .interactionChanged, let baseline = session?.destination?.baseline,
                       let kind = keys.interaction(after: baseline) { why += " Detected: \(kind.label)." }
                    last = LastDictation(text: text, note: why, pasted: false)
                    notice = ("Not pasted", why)
                case .unverified(let reason):
                    last = LastDictation(text: text, note: Overlay.own(reason.message), pasted: false)
                    notice = ("Check the text", Overlay.own(reason.message))
                }
            }
        } catch is CancellationError {
        } catch {
            await audio.cancel(sessionID: id)
            if lifecycle.state != .cancelling(id) { notice = ("Dictation stopped", error.localizedDescription) }
        }
        // The microphone is closed and every late result is rejected before the next press is accepted.
        if let stop = session?.stop { _ = await stop.value }
        await audio.cancel(sessionID: id)
        let waiting = await TextInsertion.hasPendingClipboardRecovery
        // Nothing suspends from here on: once the lifecycle is free a new press may start, and this
        // session must not touch the panel of the next one.
        lifecycle.finish(id)
        keys.recordingEnded()
        session = nil
        bars = []
        clipboardWaiting = waiting
        if let notice { notify(notice.title, notice.detail) } else { show(nil) }
        if reloadWhenIdle { reload() }
    }

    // MARK: After a dictation

    func copyLast() {
        guard let last else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(last.text, forType: .string)
    }

    func restoreClipboard() {
        Task {
            let outcome = await TextInsertion.retryClipboardRestoration()
            clipboardWaiting = await TextInsertion.hasPendingClipboardRecovery
            switch outcome {
            case .restored: notify("Clipboard restored", "What you had copied before the dictation is back.")
            case .nothingToRestore: break
            case .clipboardChanged: notify("Clipboard kept", "You copied something newer, so it was left alone.")
            case .failed: notify("Clipboard not restored", "Try again, or discard the saved clipboard.")
            }
        }
    }

    func discardSavedClipboard() {
        Task {
            await TextInsertion.dismissClipboardRecovery()
            clipboardWaiting = await TextInsertion.hasPendingClipboardRecovery
        }
    }

    // MARK: Overlay

    private func show(_ overlay: Overlay?) {
        if case .notice = overlay {} else { noticeTask?.cancel() }
        self.overlay = overlay
        onOverlayChange(overlay)
    }

    private func notify(_ title: String, _ detail: String) {
        noticeTask?.cancel()
        show(.notice(title: title, detail: detail))
        noticeTask = Task {
            // Long enough to read: about 3 seconds for a short line, up to 8 for a long one.
            do { try await Task.sleep(for: .seconds(min(8, 2.5 + Double(detail.count) / 40))) } catch { return }
            show(nil)
        }
    }
}
