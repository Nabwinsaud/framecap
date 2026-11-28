import AppKit
import SwiftUI

/// Focused "choose the area" step, shown when you press Record in Area mode
/// (the same pattern as macOS's ⌘⇧5 and CleanShot):
/// the screen dims, the selection stays bright, and a toolbar under it offers
/// aspect ratios, the output size, Cancel and Record.
@MainActor
enum AreaPicker {
    private static var window: NSWindow?

    /// Returns the chosen area in AppKit global coordinates, or nil if cancelled.
    static func run(on screen: NSScreen, initial: CGRect?, aspect: Recorder.Aspect) async -> (CGRect, Recorder.Aspect)? {
        let frame = screen.frame
        // AppKit (bottom-left origin) <-> SwiftUI view (top-left origin) for this screen.
        func toLocal(_ r: CGRect) -> CGRect { CGRect(x: r.minX - frame.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height) }
        func toGlobal(_ r: CGRect) -> CGRect { CGRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height) }
        let start = initial.map(toLocal).flatMap { CGRect(origin: .zero, size: frame.size).contains($0) ? $0 : nil }

        return await withCheckedContinuation { continuation in
            var finished = false
            let view = AreaPickerView(bounds: frame.size, scale: screen.backingScaleFactor,
                                      initial: start, aspect: aspect) { rect, aspect in
                guard !finished else { return }
                finished = true
                AreaPicker.window?.orderOut(nil)
                AreaPicker.window = nil
                continuation.resume(returning: rect.map { (toGlobal($0), aspect) })
            }
            let picker = KeyableWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            picker.level = .screenSaver
            picker.isOpaque = false
            picker.backgroundColor = .clear
            picker.isReleasedWhenClosed = false
            picker.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            picker.contentView = NSHostingView(rootView: view)
            picker.setFrame(frame, display: true)
            window = picker
            NSApp.activate()
            picker.makeKeyAndOrderFront(nil)
        }
    }
}

private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private struct AreaPickerView: View {
    let bounds: CGSize
    let scale: CGFloat
    let onDone: (CGRect?, Recorder.Aspect) -> Void

    @State private var rect: CGRect
    @State private var aspect: Recorder.Aspect
    @State private var drag: DragMode?

    private enum DragMode { case move(CGRect), resize(anchor: CGPoint), draw }
    private let minSide: CGFloat = 60

    init(bounds: CGSize, scale: CGFloat, initial: CGRect?, aspect: Recorder.Aspect,
         onDone: @escaping (CGRect?, Recorder.Aspect) -> Void) {
        self.bounds = bounds
        self.scale = scale
        self.onDone = onDone
        _aspect = State(initialValue: aspect)
        _rect = State(initialValue: initial ?? Self.centered(in: bounds, ratio: aspect.ratio ?? 16 / 9))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Dimmed surroundings with a bright hole. This layer handles all dragging.
            Path { path in
                path.addRect(CGRect(origin: .zero, size: bounds))
                path.addRect(rect)
            }
            .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
            .contentShape(Rectangle())
            .gesture(dragGesture)

            Rectangle().path(in: rect)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [0, 7]))
                .allowsHitTesting(false)

            ForEach(Array(corners(of: rect).enumerated()), id: \.offset) { _, corner in
                Circle()
                    .fill(.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.3)))
                    .frame(width: 12, height: 12)
                    .position(corner)
                    .allowsHitTesting(false)
            }

            hint.position(x: bounds.width / 2, y: 64)
            toolbar.position(toolbarPosition)
        }
        .frame(width: bounds.width, height: bounds.height)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            aspectChips
            separator
            sizeLabel
            separator
            cancelButton
            recordButton
        }
        .padding(6)
        .padding(.leading, 2)
        .background(Capsule().fill(Color.black.opacity(0.82)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
        .fixedSize()
    }

    private var aspectChips: some View {
        ForEach(Recorder.Aspect.allCases) { option in
            Button(option.rawValue) { select(option) }
                .buttonStyle(PickerChipStyle(selected: aspect == option))
        }
    }

    private var separator: some View {
        Divider().frame(height: 18).padding(.horizontal, 4)
    }

    private var sizeLabel: some View {
        let width = Int(rect.width * scale) / 2 * 2
        let height = Int(rect.height * scale) / 2 * 2
        return Text("\(width) × \(height)")
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.85))
            .frame(minWidth: 84)
    }

    private var cancelButton: some View {
        Button("Cancel") { onDone(nil, aspect) }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(PickerChipStyle(selected: false))
    }

    private var recordButton: some View {
        Button { onDone(rect, aspect) } label: {
            HStack(spacing: 6) {
                Circle().fill(.white).frame(width: 8, height: 8)
                Text("Record").font(.system(size: 13, weight: .semibold))
            }
            .padding(.horizontal, 14)
            .frame(height: 30)
            .foregroundStyle(.white)
            .background(Capsule().fill(Color.red.gradient))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
    }

    private func select(_ option: Recorder.Aspect) {
        aspect = option
        rect = reshape(rect, to: option)
    }

    private var toolbarPosition: CGPoint {
        let height: CGFloat = 42
        let x = min(max(rect.midX, 300), bounds.width - 300)
        if rect.maxY + 16 + height < bounds.height - 8 { return CGPoint(x: x, y: rect.maxY + 16 + height / 2) }
        if rect.minY - 16 - height > 40 { return CGPoint(x: x, y: rect.minY - 16 - height / 2) }
        return CGPoint(x: x, y: rect.maxY - 16 - height / 2)
    }

    private var hint: some View {
        Text("Drag to move · Drag a corner to resize · Drag outside to draw · Return to record · Esc to cancel")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.black.opacity(0.7)))
            .allowsHitTesting(false)
    }

    // MARK: Dragging

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if drag == nil { drag = mode(at: value.startLocation) }
                switch drag {
                case let .move(start):
                    var r = start.offsetBy(dx: value.translation.width, dy: value.translation.height)
                    r.origin.x = min(max(r.minX, 0), bounds.width - r.width)
                    r.origin.y = min(max(r.minY, 0), bounds.height - r.height)
                    rect = r
                case let .resize(anchor):
                    rect = sized(from: anchor, to: value.location)
                case .draw:
                    rect = sized(from: value.startLocation, to: value.location)
                case nil:
                    break
                }
            }
            .onEnded { _ in drag = nil }
    }

    private func mode(at point: CGPoint) -> DragMode {
        let cs = corners(of: rect)
        if let i = cs.firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 20 }) {
            return .resize(anchor: cs[(i + 2) % 4])
        }
        return rect.contains(point) ? .move(rect) : .draw
    }

    private func sized(from anchor: CGPoint, to point: CGPoint) -> CGRect {
        let p = CGPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
        var w = max(abs(p.x - anchor.x), minSide)
        var h = max(abs(p.y - anchor.y), minSide)
        if let r = aspect.ratio { if w / h > r { w = h * r } else { h = w / r } }
        return CGRect(x: p.x < anchor.x ? anchor.x - w : anchor.x,
                      y: p.y < anchor.y ? anchor.y - h : anchor.y,
                      width: w, height: h).integral
    }

    /// Keeps the center and roughly the same size when the ratio changes.
    private func reshape(_ r: CGRect, to option: Recorder.Aspect) -> CGRect {
        guard let ratio = option.ratio else { return r }
        var w = (r.width * r.height * ratio).squareRoot()
        var h = w / ratio
        let fit = min(1, bounds.width * 0.95 / w, bounds.height * 0.95 / h)
        w *= fit
        h *= fit
        var n = CGRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h).integral
        n.origin.x = min(max(n.minX, 0), bounds.width - n.width)
        n.origin.y = min(max(n.minY, 0), bounds.height - n.height)
        return n
    }

    private static func centered(in bounds: CGSize, ratio: CGFloat) -> CGRect {
        var w = bounds.width * 0.6
        var h = w / ratio
        if h > bounds.height * 0.7 {
            h = bounds.height * 0.7
            w = h * ratio
        }
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h).integral
    }

    /// Top-left, top-right, bottom-right, bottom-left: index + 2 is the opposite corner.
    private func corners(of r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }
}

private struct PickerChipStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .foregroundStyle(.white)
            .background(Capsule().fill(selected ? Color.accentColor : Color.white.opacity(configuration.isPressed ? 0.2 : 0.1)))
            .contentShape(Capsule())
    }
}

/// Thin dotted frame around the area while recording. Click-through, and as one of
/// Framecap's own windows it never appears in the video.
@MainActor
final class RecordingFrame {
    private let panel: NSPanel = {
        let panel = NSPanel.overlay(size: CGSize(width: 10, height: 10), level: .floating, interactive: false)
        panel.hasShadow = false
        panel.contentView = DottedFrameView()
        return panel
    }()

    func show(_ rect: CGRect, recording: Bool) {
        (panel.contentView as? DottedFrameView)?.recording = recording
        panel.contentView?.needsDisplay = true
        panel.setFrame(rect.insetBy(dx: -3, dy: -3), display: true)
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

private final class DottedFrameView: NSView {
    var recording = false

    override func draw(_ dirtyRect: NSRect) {
        let area = bounds.insetBy(dx: 3, dy: 3)
        func dots(_ rect: CGRect, width: CGFloat) -> NSBezierPath {
            let path = NSBezierPath(rect: rect)
            path.lineWidth = width
            path.lineCapStyle = .round
            path.setLineDash([0, 8], count: 2, phase: 0)
            return path
        }
        NSColor.black.withAlphaComponent(0.45).setStroke()   // contrast on light content
        dots(area.offsetBy(dx: 0, dy: -1), width: 3.5).stroke()
        (recording ? NSColor.systemRed : NSColor.white).setStroke()
        dots(area, width: 3).stroke()
    }
}
