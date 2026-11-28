import AppKit
import AVFoundation

/// Draggable, always-on-top webcam window. It's a real window, so the screen
/// recording captures it directly with no compositing step.
@MainActor
final class CameraBubble: ObservableObject {
    enum Size: String, CaseIterable, Identifiable {
        case small = "S", medium = "M", large = "L"
        var id: Self { self }
        var points: CGFloat {
            switch self {
            case .small: 160
            case .medium: 220
            case .large: 300
            }
        }
    }

    enum Shape: String, CaseIterable, Identifiable {
        case square = "Square", circle = "Circle", rectangle = "Rectangle"
        var id: Self { self }
    }

    @Published private(set) var isVisible = false
    /// "Include my camera" setting. The bubble itself shows only while you position it
    /// (right after switching this on) and while recording; it closes when recording ends.
    @Published var enabled = Prefs.get("cameraEnabled", false) {
        didSet {
            Prefs.set(enabled, "cameraEnabled")
            if enabled { show() } else { hide() }
        }
    }
    @Published private(set) var accessDenied = false
    @Published private(set) var devices: [Devices.Item] = Devices.cameras()

    @Published var deviceID = Prefs.get("cameraID", "") {
        didSet {
            Prefs.set(deviceID, "cameraID")
            if isVisible { camera.start(deviceID: deviceID) { [weak self] in self?.applyMirror() } }
        }
    }
    @Published var size = Size(rawValue: Prefs.get("bubbleSize", "")) ?? .medium {
        didSet { Prefs.set(size.rawValue, "bubbleSize"); layout() }
    }
    @Published var shape = Shape(rawValue: Prefs.get("bubbleShape", "")) ?? .square {
        didSet { Prefs.set(shape.rawValue, "bubbleShape"); layout() }
    }
    @Published var mirrored = Prefs.get("mirrored", true) {
        didSet { Prefs.set(mirrored, "mirrored"); applyMirror() }
    }

    private var panel: NSPanel?
    private var preview: AVCaptureVideoPreviewLayer?
    private let camera = CameraSession()

    /// Stable once created: the panel is reused, never rebuilt.
    var windowID: CGWindowID? { panel.map { CGWindowID($0.windowNumber) } }

    func refreshDevices() { devices = Devices.cameras() }

    func show() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            accessDenied = false
        case .notDetermined:
            Task {
                if await AVCaptureDevice.requestAccess(for: .video) { show() } else { denied() }
            }
            return
        default:
            denied()   // no crash, the bubble just doesn't appear
            return
        }

        let panel = self.panel ?? makePanel()
        self.panel = panel
        layout()
        panel.orderFrontRegardless()
        camera.start(deviceID: deviceID) { [weak self] in self?.applyMirror() }
        isVisible = true
    }

    private func denied() {
        accessDenied = true
        if enabled { enabled = false }
    }

    func hide() {
        panel?.orderOut(nil)
        camera.stop()
        isVisible = false
    }

    /// System panel with Center Stage, Portrait, Studio Light and other camera effects.
    func showEffects() {
        AVCaptureDevice.showSystemUserInterface(.videoEffects)
    }

    /// Square and circle use the size as-is; rectangle is a wider 16:9 frame.
    private var frameSize: CGSize {
        let d = size.points
        return shape == .rectangle ? CGSize(width: (d * 1.4).rounded(), height: (d * 1.4 * 9 / 16).rounded())
                                   : CGSize(width: d, height: d)
    }

    private func makePanel() -> NSPanel {
        let d = size.points
        let panel = NSPanel.overlay(size: CGSize(width: d, height: d), level: .floating, interactive: true)

        // White backing = the border. It also gives the window a solid shape, so the shadow follows it.
        let view = DraggableView(frame: NSRect(x: 0, y: 0, width: d, height: d))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.cgColor
        view.layer?.masksToBounds = true

        let preview = AVCaptureVideoPreviewLayer(session: camera.session)
        preview.videoGravity = .resizeAspectFill
        preview.masksToBounds = true
        view.layer?.addSublayer(preview)
        self.preview = preview
        panel.contentView = view

        if let screen = NSScreen.underMouse?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.minX + 40, y: screen.minY + 40))   // bottom-left
        }
        return panel
    }

    /// Resizes around the current center so the bubble doesn't jump.
    private func layout() {
        guard let panel, let view = panel.contentView, let preview else { return }
        let s = frameSize
        let border: CGFloat = 3
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        panel.setFrame(NSRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height), display: true)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius = switch shape {
        case .circle: s.height / 2
        case .square: s.height * 0.18
        case .rectangle: s.height * 0.16
        }
        view.layer?.cornerRadius = radius
        preview.frame = view.bounds.insetBy(dx: border, dy: border)
        preview.cornerRadius = radius - border
        CATransaction.commit()
        panel.invalidateShadow()
    }

    private func applyMirror() {
        guard let connection = preview?.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }
}

/// Owns the AVCaptureSession and touches it only on one serial queue, so the main
/// thread never blocks and start/stop/switch can't run out of order.
private final class CameraSession: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Framecap.camera")
    private var currentID: String?   // queue only

    func start(deviceID: String, then done: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            configure(deviceID)
            if !session.isRunning { session.startRunning() }
            Task { @MainActor in done() }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure(_ id: String) {
        let device = (id.isEmpty ? nil : AVCaptureDevice(uniqueID: id))
            ?? AVCaptureDevice.systemPreferredCamera
            ?? AVCaptureDevice.default(for: .video)
        guard let device, device.uniqueID != currentID,
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        if session.canAddInput(input) {
            session.addInput(input)
            currentID = device.uniqueID
        }
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        session.commitConfiguration()
    }
}

private final class DraggableView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}
