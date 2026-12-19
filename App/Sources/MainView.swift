// SPDX-License-Identifier: GPL-3.0-only
import HushbatDictationCore
import HushbatDictationKit
import SwiftUI

/// The one window: what is still needed, which model listens, and how a dictation starts.
struct MainView: View {
    let model: AppModel
    @State private var confirming: ModelRow?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if model.clipboardWaiting { clipboardBanner }
                if model.hushbatRunning { sharedShortcutBanner }
                section("Permissions") { permissions }
                section("Speech model", note: "Runs on this Mac. Nothing is downloaded until you press Download.") { modelList }
                section("Dictation") { dictation }
                if let last = model.last { section("Last dictation", note: "Kept until the next one. Never saved to disk.") { lastDictation(last) } }
                footer
            }
            .padding(24)
        }
        .defaultScrollAnchor(.top)
        .frame(width: 560)
        .frame(minHeight: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog(confirming.map { ($0.missingBytes > 0 ? "Download " : "Repair ") + $0.component.title + "?" } ?? "", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { row in
            Button(row.missingBytes > 0 ? "Download \(ModelFacts.size(row.missingBytes))" : "Check and repair") {
                model.install(row.component)
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("From huggingface.co/\(ModelFacts.source(row.component)). Only files that are missing or fail their check are downloaded, and every file is checked against a pinned SHA-256 before it is used.\n\nLicence: \(ModelFacts.licence(row.component)).")
        }
    }

    // MARK: Header

    private var header: some View {
        let readiness = model.readiness
        return HStack(alignment: .top, spacing: 14) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.17, blue: 0.24), Color(red: 0.07, green: 0.07, blue: 0.11)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 52, height: 52)
                .overlay(Image(systemName: "waveform").font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color(red: 0.36, green: 0.86, blue: 0.56)))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Hushbat Open").font(.system(size: 20, weight: .semibold))
                    Spacer()
                    HStack(spacing: 6) {
                        Circle().fill(readiness.isReady ? Color.green : Color.orange).frame(width: 8, height: 8)
                        Text(readiness.title).font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
                Text(readiness.detail(instruction: model.settings.instruction + " The text is put where your cursor is."))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var clipboardBanner: some View {
        banner(icon: "doc.on.clipboard", tint: .orange,
               text: "What you had copied before the last dictation could not be put back. Nothing is pasted until this is settled.") {
            Button("Restore") { model.restoreClipboard() }
            Button("Discard") { model.discardSavedClipboard() }
        }
    }

    private var sharedShortcutBanner: some View {
        banner(icon: "exclamationmark.triangle", tint: .orange,
               text: "Hushbat is also running. If both use the same shortcut, only one of them hears it: quit one, or choose another shortcut below.") {
            EmptyView()
        }
    }

    private func banner(icon: String, tint: Color, text: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.10)))
    }

    // MARK: Permissions

    private var permissions: some View {
        VStack(spacing: 0) {
            permission(icon: "mic", title: "Microphone", detail: "Open only while you dictate. No audio is kept.",
                       allowed: model.microphoneAllowed, action: "Allow") { model.requestMicrophone() }
            Divider().padding(.leading, 44)
            permission(icon: "accessibility", title: "Accessibility",
                       detail: "To see the shortcut, and to check the text field before anything is pasted.",
                       allowed: model.accessibilityAllowed, action: "Open Settings") { model.requestAccessibility() }
        }
    }

    private func permission(icon: String, title: String, detail: String, allowed: Bool, action: String,
                            perform: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 15)).frame(width: 20).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if allowed {
                Label("Allowed", systemImage: "checkmark.circle.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
            } else {
                Button(action, action: perform)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    // MARK: Models

    private var modelList: some View {
        VStack(spacing: 0) {
            ForEach(model.models) { row in
                if row.id != model.models.first?.id { Divider().padding(.leading, 44) }
                modelRow(row)
            }
            if let problem = model.storeProblem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.red).padding(12)
            }
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(model.modelFolder?.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~") ?? "")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Show in Finder") { model.showModelFolder() }.buttonStyle(.link).font(.system(size: 11))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private func modelRow(_ row: ModelRow) -> some View {
        let isFinal = row.component == .finalSpeech
        let engine: SpeechEngine = row.component == .streaming ? .nemotron : .whisper
        let selected = isFinal ? model.settings.wantsFinalModel : model.settings.speech == engine
        return HStack(alignment: .top, spacing: 12) {
            Button {
                if isFinal { model.useFinalModel(!selected) } else { model.chooseRecognizer(engine) }
            } label: {
                Image(systemName: isFinal ? (selected ? "checkmark.square.fill" : "square")
                                          : (selected ? "largecircle.fill.circle" : "circle"))
                    .font(.system(size: 16))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .frame(width: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isFinal ? "Use \(row.component.title)" : "Listen with \(row.component.title)")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.component.title).font(.system(size: 13, weight: .medium))
                    Text(ModelFacts.size(row.totalBytes)).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Text(ModelFacts.summary(row.component)).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                activity(row)
            }
            Spacer(minLength: 8)
            modelAction(row)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    @ViewBuilder private func activity(_ row: ModelRow) -> some View {
        switch row.activity {
        case .idle:
            if selectedAndFailed(row), case .failed(let reason) = model.engine {
                Text(reason).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        case .checking(let fraction):
            ProgressView(value: fraction) { Text("Checking files").font(.system(size: 11)) }.padding(.top, 2)
        case .downloading(let fraction):
            ProgressView(value: fraction) { Text("Downloading · \(Int(fraction * 100))%").font(.system(size: 11)) }.padding(.top, 2)
        case .verifying:
            HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Checking every file against its hash").font(.system(size: 11)) }
        case .verified:
            Label("Every file matches its hash", systemImage: "checkmark.seal").font(.system(size: 11)).foregroundStyle(.green)
        case .failed(let reason):
            Text(reason).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func selectedAndFailed(_ row: ModelRow) -> Bool {
        row.component == model.settings.liveComponent
    }

    private func needsRepair(_ row: ModelRow) -> Bool {
        guard row.installed else { return false }
        if case .failed = row.activity { return true }
        if case .failed = model.engine { return selectedAndFailed(row) }
        return false
    }

    @ViewBuilder private func modelAction(_ row: ModelRow) -> some View {
        if row.activity.isBusy {
            Button("Cancel") { model.cancelModelTask(row.component) }
        } else if needsRepair(row) {
            // The sizes are right but a file failed its hash: install checks every file and replaces those.
            Button("Repair") { confirming = row }
        } else if row.installed {
            VStack(alignment: .trailing, spacing: 4) {
                Label("Installed", systemImage: "checkmark.circle.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
                Button("Verify") { model.verify(row.component) }.buttonStyle(.link).font(.system(size: 11))
            }
        } else {
            Button(row.missingBytes < row.totalBytes ? "Repair" : "Download") { confirming = row }
        }
    }

    // MARK: Dictation

    private var dictation: some View {
        VStack(spacing: 0) {
            setting("Shortcut") {
                Picker("", selection: Binding(get: { model.settings.shortcut }, set: { value in model.change { $0.shortcut = value } })) {
                    ForEach(HoldShortcut.allCases, id: \.self) { Text($0.glyphs).tag($0) }
                }.labelsHidden().fixedSize()
                Picker("", selection: Binding(get: { model.settings.behavior }, set: { value in model.change { $0.behavior = value } })) {
                    Text("Hold to talk").tag(KeyboardActivationBehavior.hold)
                    Text("Press to start and stop").tag(KeyboardActivationBehavior.toggle)
                }.labelsHidden().fixedSize()
            }
            Divider().padding(.leading, 12)
            setting("Middle mouse button", detail: "Hold it to talk, or double-click to keep listening. Off by default: apps lose their own middle click.") {
                Toggle("", isOn: Binding(get: { model.settings.middleMouse }, set: { value in model.change { $0.middleMouse = value } }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Divider().padding(.leading, 12)
            setting("Microphone") {
                Picker("", selection: Binding(get: { model.settings.microphoneUID }, set: { value in model.change { $0.microphoneUID = value } })) {
                    Text("System default").tag(String?.none)
                    ForEach(model.devices) { Text($0.name).tag(String?.some($0.uid)) }
                    if let uid = model.settings.microphoneUID, !model.devices.contains(where: { $0.uid == uid }) {
                        Text("Not connected").tag(String?.some(uid))
                    }
                }.labelsHidden().fixedSize()
            }
            Divider().padding(.leading, 12)
            Text("Escape cancels a dictation. Nothing is pasted if the text field changed, if you typed or clicked in the meantime, or into a password field. Return is never pressed for you.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 9)
        }
    }

    private func setting(_ title: String, detail: String? = nil, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    // MARK: Last dictation and footer

    private func lastDictation(_ last: LastDictation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(last.text).font(.system(size: 13)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: last.pasted ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(last.pasted ? .green : .orange)
                Text(last.note).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Copy") { model.copyLast() }
            }
        }
        .padding(12)
    }

    private var footer: some View {
        Link(destination: HushbatOpen.hushbatURL) {
            HStack(spacing: 6) {
                Text(HushbatOpen.hushbatLine).font(.system(size: 12, weight: .medium))
                Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .semibold))
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.top, 2)
    }

    private func section(_ title: String, note: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(0.6).foregroundStyle(.secondary)
                if let note { Text(note).font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            content()
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        }
    }
}
