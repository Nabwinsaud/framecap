import AppKit
import AVFoundation

enum Devices {
    struct Item: Identifiable, Hashable {
        let id: String      // AVCaptureDevice.uniqueID
        let name: String
    }

    static func cameras() -> [Item] {
        discover([.builtInWideAngleCamera, .continuityCamera, .external], media: .video)
    }

    static func microphones() -> [Item] {
        discover([.microphone, .external], media: .audio)
    }

    private static func discover(_ types: [AVCaptureDevice.DeviceType], media: AVMediaType) -> [Item] {
        var seen = Set<String>()
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: media, position: .unspecified)
            .devices
            .filter { seen.insert($0.uniqueID).inserted }
            .map { Item(id: $0.uniqueID, name: $0.localizedName) }
    }
}

/// Small typed wrapper over UserDefaults for remembered settings.
enum Prefs {
    static func get<T>(_ key: String, _ fallback: T) -> T {
        UserDefaults.standard.object(forKey: key) as? T ?? fallback
    }

    static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}

@MainActor
extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    static func with(id: CGDirectDisplayID) -> NSScreen? {
        screens.first { $0.displayID == id }
    }

    static var underMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main
    }
}

@MainActor
extension NSPanel {
    /// Borderless floating panel that never steals focus, stays on every Space
    /// and over full-screen apps, and doesn't hide when Framecap is in the background.
    static func overlay(size: CGSize, level: NSWindow.Level, interactive: Bool) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = interactive
        panel.level = level
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = !interactive
        panel.isMovableByWindowBackground = interactive
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        return panel
    }
}

/// The main SwiftUI window, found by its scene id.
@MainActor
enum MainWindow {
    static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }
    }

    static func hide() { window?.orderOut(nil) }

    static func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}
