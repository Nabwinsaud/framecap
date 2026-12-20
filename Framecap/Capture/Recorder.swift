import AppKit
import AVFoundation
import ScreenCaptureKit

/// App state and recording flow: settings → (area pick) → countdown → capture → finalize.
@MainActor
final class Recorder: ObservableObject {
    enum Phase: Equatable { case idle, selecting, preparing, countdown(Int), recording, paused, finishing }

    enum Mode: String, CaseIterable, Identifiable {
        case display, window, area
        var id: Self { self }
        var title: String {
            switch self {
            case .display: "Full Screen"
            case .window: "Window"
            case .area: "Area"
            }
        }
        var icon: String {
            switch self {
            case .display: "display"
            case .window: "macwindow"
            case .area: "rectangle.dashed"
            }
        }
    }

    enum Aspect: String, CaseIterable, Identifiable {
        case free = "Free", wide = "16:9", vertical = "9:16", square = "1:1", classic = "4:3"
        var id: Self { self }
        var ratio: CGFloat? {
            switch self {
            case .free: nil
            case .wide: 16 / 9
            case .vertical: 9 / 16
            case .square: 1
            case .classic: 4 / 3
            }
        }
    }

    struct Area: Equatable {
        var rect: CGRect                 // AppKit global coordinates (points, bottom-left origin)
        var displayID: CGDirectDisplayID
    }

    struct WindowItem: Identifiable, Hashable {
        let id: CGWindowID
        let title: String
        let app: String
    }

    enum RecorderError: LocalizedError {
        case noDisplay, noWindow, micDenied
        var errorDescription: String? {
            switch self {
            case .noDisplay: "That screen isn't available anymore."
            case .noWindow: "Choose a window to record."
            case .micDenied: "Microphone access is off. Turn it on in System Settings → Privacy & Security."
            }
        }
    }

    static weak var current: Recorder?

    static let folder: URL = {
        let url = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Framecap", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    // State
    @Published private(set) var phase: Phase = .idle { didSet { updateOutline() } }
    @Published var lastError: String?
    @Published private(set) var needsScreenPermission = false
    @Published private(set) var lastRecording: URL?
    @Published private(set) var lastThumbnail: NSImage?
    @Published private(set) var windows: [WindowItem] = []
    @Published private(set) var microphones: [Devices.Item] = Devices.microphones()
    @Published private(set) var area: Area?
    @Published var windowID: CGWindowID?

    // Settings (remembered)
    @Published var mode = Mode(rawValue: Prefs.get("mode", "")) ?? .display {
        didSet {
            Prefs.set(mode.rawValue, "mode")
            if mode == .window { Task { await refreshWindows() } }
        }
    }
    @Published var aspect = Aspect(rawValue: Prefs.get("aspect", "")) ?? .free {
        didSet { Prefs.set(aspect.rawValue, "aspect") }
    }
    @Published var fps = Prefs.get("fps", 60) { didSet { Prefs.set(fps, "fps") } }
    @Published var showsCursor = Prefs.get("showsCursor", true) { didSet { Prefs.set(showsCursor, "showsCursor") } }
    @Published var countdown = Prefs.get("countdown", true) { didSet { Prefs.set(countdown, "countdown") } }
    @Published var includeMic = Prefs.get("includeMic", true) { didSet { Prefs.set(includeMic, "includeMic") } }
    @Published var micID = Prefs.get("micID", "") { didSet { Prefs.set(micID, "micID") } }
    @Published var noiseReduction = Prefs.get("noiseReduction", true) { didSet { Prefs.set(noiseReduction, "noiseReduction") } }
    @Published var includeSystemAudio = Prefs.get("includeSystemAudio", true) { didSet { Prefs.set(includeSystemAudio, "includeSystemAudio") } }

    let camera: CameraBubble
    private var engine: CaptureEngine?
    private var finalURL: URL?
    private var cleansVoice = false   // run Voice Isolation over the mic after recording
    private var startedAt = Date()
    private var pausedAt: Date?
    private var pausedTotal: TimeInterval = 0
    private let controlBar = ControlBar()
    private let frame = RecordingFrame()
    private let countdownOverlay = CountdownOverlay()

    var isActive: Bool { phase == .recording || phase == .paused }

    init(camera: CameraBubble) {
        self.camera = camera
        Self.current = self
        HotKey.registerOptionCommandR { [weak self] in
            Task { await self?.toggle() }
        }
    }

    // MARK: - Actions

    func toggle() async {
        switch phase {
        case .idle: await start()
        case .recording, .paused: await stop()
        case .countdown: phase = .idle   // cancels the countdown
        default: break
        }
    }

    func start() async {
        guard phase == .idle else { return }
        lastError = nil
        needsScreenPermission = false
        if mode == .area {
            guard await chooseArea() else { return }   // cancelled
        }
        phase = .preparing
        if camera.enabled { camera.show() }
        do {
            if mode == .window, windowID == nil { throw RecorderError.noWindow }
            if includeMic, !(await AVCaptureDevice.requestAccess(for: .audio)) { throw RecorderError.micDenied }

            let plan = try await makePlan()
            MainWindow.hide()

            if countdown {
                for n in stride(from: 3, through: 1, by: -1) {
                    phase = .countdown(n)
                    countdownOverlay.show(n, on: plan.screen)
                    try await Task.sleep(for: .seconds(1))
                    guard case .countdown = phase else {   // cancelled
                        countdownOverlay.hide()
                        camera.hide()
                        MainWindow.show()
                        return
                    }
                }
                countdownOverlay.hide()
            }

            let engine = try CaptureEngine(filter: plan.filter, config: plan.config, options: plan.options)
            engine.onStreamStopped = { [weak self] error in
                Task { @MainActor in await self?.streamStopped(error) }
            }
            try await engine.start()

            self.engine = engine
            finalURL = plan.finalURL
            cleansVoice = plan.options.mic?.noiseReduction == true
            startedAt = Date()
            pausedAt = nil
            pausedTotal = 0
            phase = .recording
            controlBar.show(for: self, on: plan.screen)
        } catch {
            countdownOverlay.hide()
            camera.hide()
            phase = .idle
            needsScreenPermission = (error as NSError).code == SCStreamError.Code.userDeclined.rawValue
            lastError = needsScreenPermission
                ? "Framecap needs Screen Recording permission. Turn it on, then quit and reopen Framecap."
                : error.localizedDescription
            MainWindow.show()
        }
    }

    func openScreenRecordingSettings() {
        let url = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }

    /// Makes a file (a new recording or an edited copy) the one shown under the controls.
    func show(_ url: URL) async {
        lastRecording = url
        lastThumbnail = await Self.thumbnail(of: url).map { NSImage(cgImage: $0, size: .zero) }
    }

    func stop() async {
        guard isActive, let engine else { return }
        phase = .finishing
        controlBar.hide()
        do {
            let raw = try await engine.stop()
            let url = await finalize(raw)
            await show(url)
        } catch {
            lastError = error.localizedDescription
        }
        self.engine = nil
        camera.hide()   // camera off when the recording ends
        phase = .idle
        MainWindow.show()
    }

    func discard() async {
        guard isActive, let engine else { return }
        let alert = NSAlert()
        alert.messageText = "Discard this recording?"
        alert.informativeText = "The video will be deleted."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Keep Recording")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn, isActive else { return }

        phase = .finishing
        controlBar.hide()
        if let url = try? await engine.stop() { try? FileManager.default.removeItem(at: url) }
        self.engine = nil
        camera.hide()
        phase = .idle
        MainWindow.show()
    }

    func togglePause() {
        guard let engine else { return }
        if phase == .recording {
            engine.setPaused(true)
            pausedAt = Date()
            phase = .paused
        } else if phase == .paused {
            engine.setPaused(false)
            pausedTotal += Date().timeIntervalSince(pausedAt ?? Date())
            pausedAt = nil
            phase = .recording
        }
    }

    /// The focused area-picking step. Returns false if the user cancelled.
    private func chooseArea() async -> Bool {
        guard let screen = NSScreen.underMouse, let id = screen.displayID else { return false }
        phase = .selecting
        MainWindow.hide()
        let previous = area?.displayID == id ? area?.rect : nil
        let picked = await AreaPicker.run(on: screen, initial: previous, aspect: aspect)
        phase = .idle
        guard let (rect, chosen) = picked else {
            MainWindow.show()
            return false
        }
        area = Area(rect: rect, displayID: id)
        aspect = chosen
        return true
    }

    func refreshWindows() async {
        guard let content = try? await Self.shareableContent(desktopWindows: false, onScreenOnly: true).value else { return }
        let me = getpid()
        windows = content.windows.compactMap { window in
            guard window.windowLayer == 0, window.frame.width > 120, window.frame.height > 80,
                  let app = window.owningApplication, app.processID != me else { return nil }
            let title = window.title.flatMap { $0.isEmpty ? nil : $0 } ?? app.applicationName
            return WindowItem(id: window.windowID, title: title, app: app.applicationName)
        }
        .sorted { ($0.app, $0.title) < ($1.app, $1.title) }
        if let id = windowID, !windows.contains(where: { $0.id == id }) { windowID = nil }
    }

    func refreshDevices() {
        microphones = Devices.microphones()
    }

    // MARK: - Display helpers

    func elapsed(at date: Date) -> TimeInterval {
        guard isActive else { return 0 }
        return max(0, (pausedAt ?? date).timeIntervalSince(startedAt) - pausedTotal)
    }

    static func format(_ time: TimeInterval) -> String {
        let s = Int(time)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    // MARK: - Internals

    private struct Plan {
        let filter: SCContentFilter
        let config: SCStreamConfiguration
        let options: CaptureEngine.Options
        let finalURL: URL
        let screen: NSScreen?
    }

    private func makePlan() async throws -> Plan {
        let content = try await Self.shareableContent(desktopWindows: true, onScreenOnly: false).value
        let me = getpid()
        let bubbleID = camera.isVisible ? camera.windowID : nil
        let keep = content.windows.filter { $0.windowID == bubbleID }

        // Hide all of Framecap's own windows (now and any opened later) except the camera bubble.
        func hidingOwnWindows(on display: SCDisplay) -> SCContentFilter {
            if let app = content.applications.first(where: { $0.processID == me }) {
                return SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: keep)
            }
            let ours = content.windows.filter { $0.owningApplication?.processID == me && $0.windowID != bubbleID }
            return SCContentFilter(display: display, excludingWindows: ours)
        }

        let display: SCDisplay
        let filter: SCContentFilter
        var crop: CGRect?   // points, display-local, top-left origin

        switch mode {
        case .display:
            let id = NSScreen.underMouse?.displayID
            guard let d = content.displays.first(where: { $0.displayID == id }) ?? content.displays.first
            else { throw RecorderError.noDisplay }
            display = d
            filter = hidingOwnWindows(on: d)
        case .area:
            guard let area, let d = content.displays.first(where: { $0.displayID == area.displayID }),
                  let screen = NSScreen.with(id: area.displayID) else { throw RecorderError.noDisplay }
            display = d
            filter = hidingOwnWindows(on: d)
            let f = screen.frame
            crop = CGRect(x: area.rect.minX - f.minX, y: f.maxY - area.rect.maxY,
                          width: area.rect.width, height: area.rect.height)
        case .window:
            guard let window = content.windows.first(where: { $0.windowID == windowID }) else { throw RecorderError.noWindow }
            let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
            guard let d = content.displays.first(where: { $0.frame.contains(center) }) ?? content.displays.first
            else { throw RecorderError.noDisplay }
            display = d
            filter = SCContentFilter(display: d, including: [window] + keep)
            crop = window.frame.offsetBy(dx: -d.frame.minX, dy: -d.frame.minY)
        }

        // Native pixels (points × scale) so Retina text stays sharp.
        let scale = CGFloat(SCShareableContent.info(for: filter).pointPixelScale)
        let bounds = CGRect(origin: .zero, size: display.frame.size)
        let source = crop.map { $0.intersection(bounds) } ?? bounds
        let width = Self.even(source.width * scale)
        let height = Self.even(source.height * scale)

        let config = SCStreamConfiguration()
        config.width = width
        config.height = height
        if crop != nil { config.sourceRect = source }
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.captureResolution = .best
        config.showsCursor = showsCursor
        config.queueDepth = 8
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange   // encoder-native, no conversion
        config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        config.colorSpaceName = CGColorSpace.displayP3
        config.capturesAudio = includeSystemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2

        let name = Self.fileName()
        let finalURL = Self.folder.appendingPathComponent(name)
        // With two audio sources we record to a hidden temp file, then merge the audio into the final one.
        // Two audio tracks get mixed, and a noise-reduced mic gets cleaned, after recording.
        let postProcess = includeMic && (includeSystemAudio || noiseReduction)
        let url = postProcess ? Self.folder.appendingPathComponent(".\(UUID().uuidString).mov") : finalURL
        let mic = includeMic ? MicCapture.Options(deviceUID: micID.isEmpty ? nil : micID, noiseReduction: noiseReduction) : nil
        let options = CaptureEngine.Options(url: url, width: width, height: height, fps: fps,
                                            systemAudio: includeSystemAudio, mic: mic)
        return Plan(filter: filter, config: config, options: options, finalURL: finalURL,
                    screen: NSScreen.with(id: display.displayID))
    }

    private func finalize(_ raw: URL) async -> URL {
        guard let finalURL, raw != finalURL else { return raw }
        do {
            do {
                guard cleansVoice else { throw VoiceIsolation.IsolationError.unavailable }
                try await VoiceIsolation.run(source: raw, destination: finalURL)
            } catch {
                // No extra cleanup this time; still merge the tracks.
                try? FileManager.default.removeItem(at: finalURL)
                try await AudioMixdown.run(source: raw, destination: finalURL)
            }
            try? FileManager.default.removeItem(at: raw)
        } catch {
            // Never lose a recording: keep the two-track file instead.
            try? FileManager.default.removeItem(at: finalURL)
            try? FileManager.default.moveItem(at: raw, to: finalURL)
        }
        return finalURL
    }

    private func streamStopped(_ error: Error) async {
        // "Stop Sharing" from the menu bar is a normal stop; anything else is worth showing.
        if (error as NSError).code != SCStreamError.Code.userStopped.rawValue {
            lastError = error.localizedDescription
        }
        await stop()   // save what was recorded
    }

    /// Thin dotted frame around the recorded area during countdown and recording only.
    private func updateOutline() {
        let showing = switch phase {
        case .countdown, .recording, .paused: true
        default: false
        }
        guard showing, mode == .area, let area else {
            frame.hide()
            return
        }
        frame.show(area.rect, recording: isActive)
    }

    /// Fetches shareable content off the main actor and hands it back in a checked box.
    /// (Older SDKs don't mark SCShareableContent as sendable; it's read-only and used on the main actor.)
    private nonisolated static func shareableContent(desktopWindows: Bool, onScreenOnly: Bool) async throws -> Unchecked<SCShareableContent> {
        Unchecked(value: try await SCShareableContent.excludingDesktopWindows(!desktopWindows, onScreenWindowsOnly: onScreenOnly))
    }

    private nonisolated static func thumbnail(of url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        return try? await generator.image(at: CMTime(value: 1, timescale: 2)).image
    }

    private static func even(_ value: CGFloat) -> Int {
        max(2, Int(value.rounded()) / 2 * 2)   // encoders need even dimensions
    }

    private static func fileName() -> String {
        let formatter = DateFormatter()
        // POSIX locale: keeps the 24-hour format even when the system uses a 12-hour clock,
        // which would otherwise add "pm" behind an invisible narrow space (awkward in Terminal).
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "Recording \(formatter.string(from: Date())).mov"
    }
}

/// Wraps a value we know is safe to hand across isolation domains.
struct Unchecked<Value>: @unchecked Sendable {
    let value: Value
}
