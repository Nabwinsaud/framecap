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
    /// Google Meet-style blur behind you, done in-app. Off by default: it costs some CPU.
    @Published var blurBackground = Prefs.get("blurBackground", false) {
        didSet { Prefs.set(blurBackground, "blurBackground"); applyBlur() }
    }

    private var panel: NSPanel?
    private var pointerTimer: Timer?
    private var hoverSince: Date?
    private var ticks = 0
    private var preview: AVCaptureVideoPreviewLayer?
    private let blurLayer = CALayer()   // shows the blurred frames instead of the live preview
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
        moveOffFloatingWindows(panel)
        panel.orderFrontRegardless()
        applyCenterStage()
        startCamera()
        isVisible = true
        pointerTimer?.invalidate()
        pointerTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.dodgePointer()
                self?.watchFloatingWindows()
            }
        }
    }

    private func startCamera() {
        camera.start(deviceID: deviceID, preset: quality.preset) { [weak self] in self?.applyMirror() }
        applyBlur()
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
        let busy = Self.floatingWindowFrames(excluding: panel.windowNumber)
        var target = Self.dodged(panel.frame, from: NSEvent.mouseLocation, in: screen)
        if busy.contains(where: { $0.intersects(target) }),
           let free = Self.freeCorner(for: target.size, in: screen, avoiding: busy + [panel.frame]) {
            target = free
        }
        panel.setFrame(target, display: true, animate: true)
    }

    /// Once a second: if a picture-in-picture or other floating window moved onto the bubble, step aside.
    private func watchFloatingWindows() {
        ticks &+= 1
        guard ticks % 10 == 0, let panel, NSEvent.pressedMouseButtons == 0 else { return }
        moveOffFloatingWindows(panel, animate: true)
    }

    /// Picture-in-picture videos and other floating windows also like the bottom-right corner:
    /// if one is in the way, take the first free corner instead.
    private func moveOffFloatingWindows(_ panel: NSPanel, animate: Bool = false) {
        guard let screen = (panel.screen ?? NSScreen.underMouse)?.visibleFrame else { return }
        let busy = Self.floatingWindowFrames(excluding: panel.windowNumber)
        guard busy.contains(where: { $0.intersects(panel.frame) }) else { return }
        if let free = Self.freeCorner(for: panel.frame.size, in: screen, avoiding: busy) {
            panel.setFrame(free, display: true, animate: animate)
        }
    }

    /// Bottom-right, bottom-left, top-right, top-left.
    static func freeCorner(for size: CGSize, in screen: CGRect, avoiding busy: [CGRect]) -> CGRect? {
        let m: CGFloat = 40
        let left = screen.minX + m, right = screen.maxX - m - size.width
        let bottom = screen.minY + m, top = screen.maxY - m - size.height
        return [(right, bottom), (left, bottom), (right, top), (left, top)]
            .map { CGRect(x: $0.0, y: $0.1, width: size.width, height: size.height) }
            .first { corner in !busy.contains { $0.intersects(corner) } }
    }

    /// Other apps' floating windows (picture-in-picture and the like), in AppKit coordinates.
    private static func floatingWindowFrames(excluding id: Int) -> [CGRect] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let me = Int(ProcessInfo.processInfo.processIdentifier)
        return list.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int, (1..<Int(CGWindowLevelForKey(.mainMenuWindow))).contains(layer),
                  (window[kCGWindowOwnerPID as String] as? Int) != me,
                  (window[kCGWindowNumber as String] as? Int) != id,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let dict = window[kCGWindowBounds as String] as? NSDictionary,
                  let cg = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  cg.width < 1200   // skip full-screen system overlays
            else { return nil }
            return CGRect(x: cg.minX, y: primaryTop - cg.maxY, width: cg.width, height: cg.height)
        }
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
        blurLayer.contentsGravity = .resizeAspectFill
        blurLayer.masksToBounds = true
        blurLayer.isHidden = true
        view.layer?.addSublayer(blurLayer)
        camera.onBlurredFrame = { [weak self] image in
            Task { @MainActor in self?.blurLayer.contents = image.value }
        }
        panel.contentView = view

        if let screen = NSScreen.underMouse?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - 40 - d, y: screen.minY + 40))   // bottom-right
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
        blurLayer.frame = preview.frame
        blurLayer.cornerRadius = preview.cornerRadius
        CATransaction.commit()
        panel.invalidateShadow()
    }

    private func applyMirror() {
        guard let connection = preview?.connection, connection.isVideoMirroringSupported else { return }
        camera.setBlur(blurBackground, mirrored: mirrored)
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }

    private func applyBlur() {
        preview?.isHidden = blurBackground
        blurLayer.isHidden = !blurBackground
        if !blurBackground { blurLayer.contents = nil }   // no stale frame next time
        camera.setBlur(blurBackground, mirrored: mirrored)
    }
}

/// Owns the AVCaptureSession and touches it only on one serial queue, so the main
/// thread never blocks and start/stop/switch can't run out of order.
private final class CameraSession: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Framecap.camera")
    private var currentID: String?   // queue only

    // Blur: frames go through BackgroundBlur only while the output is attached.
    var onBlurredFrame: (@Sendable (Unchecked<CGImage>) -> Void)?   // set once, before start
    private let output = AVCaptureVideoDataOutput()
    private let videoQueue = DispatchQueue(label: "Framecap.camera.blur", qos: .userInteractive)
    private let blur = BackgroundBlur()       // videoQueue only
    private var mirrored = true               // videoQueue only

    func setBlur(_ on: Bool, mirrored: Bool) {
        videoQueue.async { [self] in self.mirrored = mirrored }
        queue.async { [self] in
            let attached = session.outputs.contains(output)
            guard on != attached else { return }
            session.beginConfiguration()
            if on, session.canAddOutput(output) {
            // The camera hardware scales frames down: blur and segmentation then work on 960x540.
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 960,
                kCVPixelBufferHeightKey as String: 540,
            ]
                output.setSampleBufferDelegate(self, queue: videoQueue)
                session.addOutput(output)
            } else if !on {
                session.removeOutput(output)
            }
            session.commitConfiguration()
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer),
              let image = blur.render(pixels, mirrored: mirrored) else { return }
        onBlurredFrame?(Unchecked(value: image))
    }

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
