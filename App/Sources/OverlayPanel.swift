// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

/// The floating panel near the bottom of the screen. It never takes focus and ignores the pointer,
/// so it cannot become the paste destination or get in the way of a click.
@MainActor
final class OverlayPanel {
    private let panel: NSPanel
    private let host: NSHostingView<OverlayView>

    init(model: AppModel) {
        host = NSHostingView(rootView: OverlayView(model: model))
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: OverlayView.canvas),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card draws its own shadow: a window shadow would keep the shape of the previous text.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = host
    }

    func update(_ overlay: Overlay?) {
        guard overlay != nil else { panel.orderOut(nil); return }
        guard !panel.isVisible else { return }
        // The panel has one size and the card grows upward inside it, so nothing has to be measured.
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let size = OverlayView.canvas
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.minY + 48, width: size.width, height: size.height),
                       display: true)
        panel.orderFrontRegardless()
    }
}

struct OverlayView: View {
    static let canvas = NSSize(width: 500, height: 190)
    let model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            card
        }
        .padding(.horizontal, 30)
        .padding(.bottom, 24)
        .frame(width: Self.canvas.width, height: Self.canvas.height)
    }

    private var card: some View {
        Group {
            switch model.overlay {
            case .listening(let text, let handsFree):
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Waveform(bars: model.bars)
                        Text(handsFree ? "Hands-free · press again to finish" : "Listening")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                        Spacer(minLength: 0)
                        Text("esc cancels")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                    if !text.isEmpty {
                        Text(Overlay.tail(of: text))
                            .font(.system(size: 15))
                            .foregroundStyle(.white)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            case .writing:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).colorScheme(.dark)
                    Text("Writing").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    Spacer(minLength: 0)
                }
            case .notice(let title, let detail):
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case nil:
                EmptyView()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.11).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
    }
}

/// The last second of the microphone, one bar per 40 ms.
struct Waveform: View {
    let bars: [Double]
    private let count = 28

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<count, id: \.self) { index in
                let offset = index - (count - bars.count)
                Capsule()
                    .fill(Color(red: 0.36, green: 0.86, blue: 0.56))
                    .frame(width: 2, height: 3 + 15 * (offset >= 0 ? bars[offset] : 0))
            }
        }
        .frame(height: 18)
    }
}
