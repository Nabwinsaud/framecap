import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

/// Trim a recording and optionally add background music. Saves a new file next to it;
/// the original recording is never changed.
@MainActor
enum Editor {
    private static var window: NSWindow?

    static func open(_ url: URL, onSaved: @escaping @MainActor (URL) -> Void) {
        window?.close()
        let view = EditorView(url: url) { saved in
            Editor.window?.close()
            Editor.window = nil
            if let saved { onSaved(saved) }
        }
        let editor = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        editor.title = "Edit · \(url.deletingPathExtension().lastPathComponent)"
        editor.isReleasedWhenClosed = false
        editor.contentView = NSHostingView(rootView: view)
        editor.center()
        window = editor
        NSApp.activate()
        editor.makeKeyAndOrderFront(nil)
    }
}

private struct EditorView: View {
    let url: URL
    let done: (URL?) -> Void

    @State private var player: AVPlayer
    @State private var duration = 0.0
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var music: URL?
    @State private var musicVolume = 0.2
    @State private var saving = false
    @State private var error: String?

    init(url: URL, done: @escaping (URL?) -> Void) {
        self.url = url
        self.done = done
        _player = State(initialValue: AVPlayer(url: url))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VideoPlayer(player: player)
                .frame(width: 640, height: 400)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            if duration > 0 {
                trimRow("Start", value: $start, in: 0...max(0.1, end - 1))
                trimRow("End", value: $end, in: min(duration, start + 1)...duration)
                Text("Keeps \(Self.format(end - start)) of \(Self.format(duration))")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Divider()
            HStack {
                Button(music == nil ? "Add music…" : "Change music…", action: pickMusic)
                if let music {
                    Text(music.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Button("Remove") { self.music = nil }
                }
            }
            if music != nil {
                HStack {
                    Text("Music volume")
                    Slider(value: $musicVolume, in: 0.05...1)
                }
                Text("Plays under your voice, loops to fit and fades out at the end.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { done(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(saving ? "Saving…" : "Save Copy", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || duration == 0)
            }
        }
        .padding(18)
        .task {
            duration = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
            end = duration
        }
        .onChange(of: start) { seek(to: start) }
        .onChange(of: end) { seek(to: end) }
        .onDisappear { player.pause() }
    }

    private func trimRow(_ label: String, value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).frame(width: 40, alignment: .leading)
            Slider(value: value, in: range)
            Text(Self.format(value.wrappedValue)).monospacedDigit().frame(width: 56, alignment: .trailing)
        }
    }

    /// Shows the exact frame at a trim point.
    private func seek(to seconds: Double) {
        player.pause()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func pickMusic() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a song or audio file"
        if panel.runModal() == .OK { music = panel.url }
    }

    private func save() {
        player.pause()
        saving = true
        error = nil
        let settings = EditExport.Settings(start: start, end: end, music: music, musicVolume: Float(musicVolume))
        let destination = Self.freeName(for: url)
        Task {
            do {
                try await EditExport.run(source: url, settings, to: destination)
                done(destination)
            } catch {
                try? FileManager.default.removeItem(at: destination)
                self.error = "Couldn't save the copy: \(error.localizedDescription)"
                saving = false
            }
        }
    }

    /// "Recording … edited.mov", then "… edited 2.mov": never overwrites a file.
    private static func freeName(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent + " edited"
        var candidate = folder.appendingPathComponent(base + ".mov")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) \(n).mov")
            n += 1
        }
        return candidate
    }

    private static func format(_ seconds: Double) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }
}
