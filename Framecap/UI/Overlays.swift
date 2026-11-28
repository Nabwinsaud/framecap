import AppKit
import SwiftUI

/// Floating pill shown while recording: timer, pause/resume, stop, discard.
/// Excluded from the recording like all of Framecap's windows.
@MainActor
final class ControlBar {
    private var panel: NSPanel?

    func show(for recorder: Recorder, on screen: NSScreen?) {
        let host = NSHostingView(rootView: ControlBarView().environmentObject(recorder))
        let size = host.fittingSize
        let panel = self.panel ?? NSPanel.overlay(size: size, level: .statusBar, interactive: true)
        self.panel = panel
        panel.contentView = host
        if let frame = (screen ?? NSScreen.main)?.visibleFrame {
            panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 10,
                                  width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
    }
}

private struct ControlBarView: View {
    @EnvironmentObject var recorder: Recorder

    var body: some View {
        let paused = recorder.phase == .paused
        HStack(spacing: 12) {
            Circle()
                .fill(paused ? Color.orange : Color.red)
                .frame(width: 10, height: 10)
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                Text(Recorder.format(recorder.elapsed(at: context.date)))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(minWidth: 48, alignment: .leading)

            Divider().frame(height: 18).overlay(Color.white.opacity(0.2))

            BarButton(icon: paused ? "play.fill" : "pause.fill", help: paused ? "Resume" : "Pause") {
                recorder.togglePause()
            }
            BarButton(icon: "stop.fill", help: "Stop and save (\(HotKey.label))", tint: .red) {
                Task { await recorder.stop() }
            }
            BarButton(icon: "trash", help: "Discard") {
                Task { await recorder.discard() }
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.85)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
        .fixedSize()
    }
}

private struct BarButton: View {
    let icon: String
    let help: String
    var tint: Color = .white
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Big 3-2-1 in the middle of the screen being recorded.
@MainActor
final class CountdownOverlay {
    private var panel: NSPanel?
    private let label = NSTextField(labelWithString: "")

    func show(_ number: Int, on screen: NSScreen?) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        label.stringValue = "\(number)"
        if let frame = (screen ?? NSScreen.main)?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - 90, y: frame.midY - 90))
        }
        panel.orderFrontRegardless()
    }

    func hide() { panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        let panel = NSPanel.overlay(size: CGSize(width: 180, height: 180), level: .screenSaver, interactive: false)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 180))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        view.layer?.cornerRadius = 40

        label.font = .monospacedDigitSystemFont(ofSize: 96, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        panel.contentView = view
        return panel
    }
}
