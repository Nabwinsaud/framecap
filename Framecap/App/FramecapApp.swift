import SwiftUI

@main
struct FramecapApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var camera: CameraBubble
    @StateObject private var recorder: Recorder

    init() {
        let camera = CameraBubble()
        _camera = StateObject(wrappedValue: camera)
        _recorder = StateObject(wrappedValue: Recorder(camera: camera))
    }

    var body: some Scene {
        Window("Framecap", id: "main") {
            MainView()
                .environmentObject(recorder)
                .environmentObject(camera)
        }
        .windowResizability(.contentSize)
        .windowStyle(.hiddenTitleBar)

        MenuBarExtra {
            MenuBarMenu().environmentObject(recorder)
        } label: {
            Image(systemName: recorder.isActive ? "record.circle.fill" : "record.circle")
        }
    }
}

private struct MenuBarMenu: View {
    @EnvironmentObject var recorder: Recorder
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(recorder.isActive ? "Stop Recording" : "Start Recording") {
            Task { await recorder.toggle() }
        }
        if recorder.isActive {
            Button(recorder.phase == .paused ? "Resume" : "Pause") { recorder.togglePause() }
        }
        Divider()
        Button("Show Framecap") {
            openWindow(id: "main")
            NSApp.activate()
        }
        Button("Open Recordings Folder") { NSWorkspace.shared.open(Recorder.folder) }
        Divider()
        Button("Quit Framecap") { NSApp.terminate(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Quitting mid-recording saves the video first instead of leaving a broken file.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let recorder = Recorder.current, recorder.isActive else { return .terminateNow }
        Task {
            await recorder.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Clicking the Dock icon brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainWindow.show() }
        return true
    }
}
