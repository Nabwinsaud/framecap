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

    enum Quality: String, CaseIterable, Identifiable {
        case hd720 = "720p", hd1080 = "1080p"
        var id: Self { self }
        var preset: AVCaptureSession.Preset { self == .hd720 ? .hd1280x720 : .hd1920x1080 }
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
            if isVisible { startCamera() }
        }
    }
    @Published var size = Size(rawValue: Prefs.get("bubbleSize", "")) ?? .medium {
        didSet { Prefs.set(size.rawValue, "bubbleSize"); layout() }
    }
    @Published var shape = Shape(rawValue: Prefs.get("bubbleShape", "")) ?? .square {
        didSet { Prefs.set(shape.rawValue, "bubbleShape"); layout() }
    }
    @Published var quality = Quality(rawValue: Prefs.get("cameraQuality", "")) ?? .hd1080 {
        didSet {
            Prefs.set(quality.rawValue, "cameraQuality")
            if isVisible { startCamera() }
        }
    }
    @Published var mirrored = Prefs.get("mirrored", true) {
        didSet { Prefs.set(mirrored, "mirrored"); applyMirror() }
    }
    /// Slide to the other side when the pointer rests on the bubble (you're working under it).
    @Published var avoidsPointer = Prefs.get("avoidsPointer", true) {
        didSet { Prefs.set(avoidsPointer, "avoidsPointer") }
    }
    /// Center Stage: the camera follows and frames your face. Only some cameras support it.
    @Published var centerStage = Prefs.get("centerStage", true) {
        didSet { Prefs.set(centerStage, "centerStage"); applyCenterStage() }
    }
    /// Portrait (background blur) can only be switched by the user in the system panel.
    var backgroundBlurOn: Bool { AVCaptureDevice.isPortraitEffectEnabled }

    private var panel: NSPanel?
    private var pointerTimer: Timer?
    private var hoverSince: Date?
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
        applyCenterStage()
        startCamera()
        isVisible = true
        pointerTimer?.invalidate()
        pointerTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.dodgePointer() }
        }
    }

    private func startCamera() {
        camera.start(deviceID: deviceID, preset: quality.preset) { [weak self] in self?.applyMirror() }
    }

    private func denied() {
        accessDenied = true
        if enabled { enabled = false }
    }

    func hide() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        panel?.orderOut(nil)
        camera.stop()
        isVisible = false
    }

    /// The half-second wait lets you still grab the bubble and drag it.
    private func dodgePointer() {
        guard avoidsPointer, let panel, let screen = panel.screen?.visibleFrame,
              NSEvent.pressedMouseButtons == 0,
              panel.frame.insetBy(dx: -20, dy: -20).contains(NSEvent.mouseLocation)
        else { hoverSince = nil; return }
        guard let since = hoverSince else { hoverSince = Date(); return }
        guard Date().timeIntervalSince(since) > 0.5 else { return }
        hoverSince = nil
        panel.setFrame(Self.dodged(panel.frame, from: NSEvent.mouseLocation, in: screen), display: true, animate: true)
    }

    /// Mirrors left↔right; if the bubble sits in the middle, flips top↔bottom instead.
    static func dodged(_ frame: CGRect, from pointer: CGPoint, in screen: CGRect) -> CGRect {
        var f = frame
        f.origin.x = screen.minX + screen.maxX - frame.maxX
        if f.insetBy(dx: -20, dy: -20).contains(pointer) {
            f.origin.x = frame.minX
            f.origin.y = screen.minY + screen.maxY - frame.maxY
        }
        return f
    }

    private func applyCenterStage() {
        AVCaptureDevice.centerStageControlMode = .cooperative   // app and Control Center can both change it
        AVCaptureDevice.isCenterStageEnabled = centerStage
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

    func start(deviceID: String, preset: AVCaptureSession.Preset, then done: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            configure(deviceID, preset)
            if !session.isRunning { session.startRunning() }
            Task { @MainActor in done() }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
    }

    private func configure(_ id: String, _ preset: AVCaptureSession.Preset) {
        let device = (id.isEmpty ? nil : AVCaptureDevice(uniqueID: id))
            ?? AVCaptureDevice.systemPreferredCamera
            ?? AVCaptureDevice.default(for: .video)
        guard let device else { return }
        session.beginConfiguration()
        if device.uniqueID != currentID, let input = try? AVCaptureDeviceInput(device: device) {
            session.inputs.forEach(session.removeInput)
            if session.canAddInput(input) {
                session.addInput(input)
                currentID = device.uniqueID
            }
        }
        // Set after the input: what a session can do depends on its camera.
        let wanted = session.canSetSessionPreset(preset) ? preset : .high
        if session.sessionPreset != wanted { session.sessionPreset = wanted }
        session.commitConfiguration()
    }
}

private final class DraggableView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}
