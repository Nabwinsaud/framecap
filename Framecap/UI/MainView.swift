import AVFoundation
import SwiftUI

/// Compact, Control Center–style launcher:
/// what to capture → what to include → record.
struct MainView: View {
    @EnvironmentObject var recorder: Recorder
    @EnvironmentObject var camera: CameraBubble

    var body: some View {
        VStack(spacing: 14) {
            header
            modePicker
            modeDetail
            sourceTiles
            footer
            if let error = recorder.lastError { errorBanner(error) }
            if let url = recorder.lastRecording {
                LastRecordingStrip(url: url, thumbnail: recorder.lastThumbnail) {
                    Editor.open(url) { saved in Task { await recorder.show(saved) } }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 18)
        .frame(width: 520)
        .ignoresSafeArea(.container, edges: .top)   // header shares the title bar row
        .focusEffectDisabled()
        .containerBackground(.thickMaterial, for: .window)
        .animation(.snappy(duration: 0.25), value: recorder.mode)
        .animation(.snappy(duration: 0.25), value: recorder.lastRecording)
        .onAppear {
            recorder.refreshDevices()
            camera.refreshDevices()
            if recorder.mode == .window { Task { await recorder.refreshWindows() } }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 66)   // traffic lights
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 20, height: 20)
            Text("Framecap").font(.headline)
            Spacer()
            IconButton(icon: "folder", help: "Open recordings folder") {
                NSWorkspace.shared.open(Recorder.folder)
            }
        }
        .frame(height: 22)
    }

    // MARK: Capture mode

    private var modePicker: some View {
        HStack(spacing: 10) {
            ForEach(Recorder.Mode.allCases) { mode in
                ModeTile(mode: mode, selected: recorder.mode == mode) { recorder.mode = mode }
            }
        }
        .disabled(recorder.phase != .idle)
    }

    private var modeDetail: some View {
        HStack(spacing: 8) {
            switch recorder.mode {
            case .display:
                Image(systemName: "display").foregroundStyle(.secondary)
                Text(screenDescription).foregroundStyle(.secondary)
                Spacer()
            case .window:
                Picker("Window", selection: $recorder.windowID) {
                    Text("Choose a window…").tag(CGWindowID?.none)
                    ForEach(recorder.windows) { window in
                        Text("\(window.app) — \(window.title)").tag(CGWindowID?.some(window.id))
                    }
                }
                .labelsHidden()
                IconButton(icon: "arrow.clockwise", help: "Refresh windows") {
                    Task { await recorder.refreshWindows() }
                }
            case .area:
                ForEach(Recorder.Aspect.allCases) { aspect in
                    Chip(title: aspect.rawValue, selected: recorder.aspect == aspect) { recorder.aspect = aspect }
                }
                Spacer(minLength: 4)
                Text("You'll place it after pressing Record")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .font(.callout)
        .frame(height: 26)
    }

    private var screenDescription: String {
        guard let screen = NSScreen.underMouse else { return "Screen under the pointer" }
        let px = screen.frame.size.applying(.init(scaleX: screen.backingScaleFactor, y: screen.backingScaleFactor))
        return "\(screen.localizedName) · \(Int(px.width)) × \(Int(px.height))"
    }

    // MARK: Sources

    private var sourceTiles: some View {
        HStack(spacing: 10) {
            SourceTile(icon: camera.enabled ? "video.fill" : "video.slash.fill",
                       title: "Camera",
                       subtitle: camera.accessDenied ? "No access" : (camera.enabled ? cameraName : "Off"),
                       isOn: camera.enabled,
                       toggle: { camera.enabled.toggle() }) {
                cameraOptions
            }
            SourceTile(icon: recorder.includeMic ? "mic.fill" : "mic.slash.fill",
                       title: "Microphone",
                       subtitle: recorder.includeMic ? micName : "Off",
                       isOn: recorder.includeMic,
                       toggle: { recorder.includeMic.toggle() }) {
                micOptions
            }
            SourceTile(icon: recorder.includeSystemAudio ? "speaker.wave.2.fill" : "speaker.slash.fill",
                       title: "System Audio",
                       subtitle: recorder.includeSystemAudio ? "Apps & browser" : "Off",
                       isOn: recorder.includeSystemAudio,
                       toggle: { recorder.includeSystemAudio.toggle() }) {
                EmptyView()
            }
        }
        .disabled(recorder.phase != .idle)
    }

    private var cameraName: String {
        camera.devices.first { $0.id == camera.deviceID }?.name ?? "Default camera"
    }

    private var micName: String {
        let name = recorder.microphones.first { $0.id == recorder.micID }?.name ?? "Default mic"
        return recorder.noiseReduction ? "\(name) · Clean" : name
    }

    private var cameraOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            OptionRow("Camera") {
                Picker("", selection: $camera.deviceID) {
                    Text("Default").tag("")
                    ForEach(camera.devices) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            OptionRow("Size") {
                Picker("", selection: $camera.size) {
                    ForEach(CameraBubble.Size.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented)
            }
            OptionRow("Shape") {
                Picker("", selection: $camera.shape) {
                    ForEach(CameraBubble.Shape.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented)
            }
            OptionRow("Quality") {
                Picker("", selection: $camera.quality) {
                    ForEach(CameraBubble.Quality.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented)
            }
            Toggle("Mirror", isOn: $camera.mirrored)
            Toggle("Move out of the way", isOn: $camera.avoidsPointer)
            Text("Slides to the other side when your pointer rests on it.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("Auto-framing (Center Stage)", isOn: $camera.centerStage)
            Text("Keeps your face centered. Works with Center Stage cameras, like an iPhone.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Toggle("Blur background", isOn: $camera.blurBackground)
            Text("Blurs everything behind you, like Google Meet.")
                .font(.caption).foregroundStyle(.secondary)
            Button("More video effects…") { camera.showEffects() }
            if camera.accessDenied {
                Text("Camera access is off: System Settings → Privacy & Security → Camera.")
                    .font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var micOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            OptionRow("Input") {
                Picker("", selection: $recorder.micID) {
                    Text("Default").tag("")
                    ForEach(recorder.microphones) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
            }
            Toggle("Noise reduction", isOn: $recorder.noiseReduction)
            Text("Removes fan, keyboard and room noise from your voice. Headphones give the best result.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Group {
                Picker("", selection: $recorder.fps) {
                    Text("30").tag(30)
                    Text("60 fps").tag(60)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 110)
                .help("Frame rate")

                ToggleIcon(icon: "cursorarrow", isOn: $recorder.showsCursor, help: "Show cursor")
                ToggleIcon(icon: "timer", isOn: $recorder.countdown, help: "3-second countdown")
            }
            .disabled(recorder.phase != .idle)

            Spacer(minLength: 8)
            recordButton
        }
    }

    private var recordButton: some View {
        let title: String = switch recorder.phase {
        case .countdown: "Cancel"
        case .finishing: "Saving…"
        case .preparing: "Starting…"
        case .recording, .paused: "Stop"
        default: "Record"
        }
        return Button { Task { await recorder.toggle() } } label: {
            HStack(spacing: 8) {
                Circle().fill(.white).frame(width: 10, height: 10)
                Text(title).font(.headline)
                Text(HotKey.label).font(.caption.monospaced()).opacity(0.7)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(height: 38)
            .background(Capsule().fill(Color.red.gradient))
            .shadow(color: .red.opacity(0.35), radius: 8, y: 3)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .disabled(recorder.phase == .finishing || recorder.phase == .preparing || recorder.phase == .selecting)
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if recorder.needsScreenPermission {
                Button("Open Settings") { recorder.openScreenRecordingSettings() }.controlSize(.small)
            }
            IconButton(icon: "xmark", help: "Dismiss") { recorder.lastError = nil }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }
}

// MARK: - Components

private struct ModeTile: View {
    let mode: Recorder.Mode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: mode.icon).font(.system(size: 22, weight: .medium))
                Text(mode.title).font(.callout.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 74)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.primary.opacity(0.06)))
                    .shadow(color: selected ? Color.accentColor.opacity(0.35) : .clear, radius: 8, y: 3)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }
}

private struct SourceTile<Options: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    let isOn: Bool
    let toggle: () -> Void
    @ViewBuilder let options: Options
    @State private var showOptions = false

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                    .background(Circle().fill(isOn ? Color.white : Color.primary.opacity(0.08)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(subtitle).font(.caption).opacity(0.8).lineLimit(1).truncationMode(.tail)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.primary.opacity(0.06)))
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .overlay(alignment: .topTrailing) {
            if Options.self != EmptyView.self {
                Button { showOptions.toggle() } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 26, height: 26)
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                        .background(Circle().fill(isOn ? Color.white.opacity(0.2) : Color.primary.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("\(title) options")
                .padding(10)
                .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                    options.padding(16).frame(width: 280)
                }
            }
        }
    }
}

private struct OptionRow<Content: View>: View {
    let label: String
    @ViewBuilder let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack {
            Text(label).frame(width: 56, alignment: .leading)
            content
        }
    }
}

private struct ToggleIcon: View {
    let icon: String
    @Binding var isOn: Bool
    let help: String

    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 28)
                .foregroundStyle(isOn ? Color.white : Color.secondary)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.07))))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(help): \(isOn ? "on" : "off")")
    }
}

private struct IconButton: View {
    let icon: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(Capsule().fill(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.07))))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct LastRecordingStrip: View {
    let url: URL
    let thumbnail: NSImage?
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "film").foregroundStyle(.secondary)
                }
            }
            .frame(width: 72, height: 44)
            .background(Color.black.opacity(0.25))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(Image(systemName: "play.fill").font(.caption).foregroundStyle(.white.opacity(0.9)))
            .onTapGesture { NSWorkspace.shared.open(url) }
            .help("Play")

            VStack(alignment: .leading, spacing: 2) {
                Text("Saved").font(.caption.weight(.semibold)).foregroundStyle(.green)
                Text(url.deletingPathExtension().lastPathComponent)
                    .font(.callout).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            IconButton(icon: "scissors", help: "Trim or add music", action: onEdit)
            IconButton(icon: "doc.on.doc", help: "Copy video (paste into Slack, Mail…)") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([url as NSURL])
            }
            IconButton(icon: "magnifyingglass", help: "Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

/// Subtle press feedback for custom buttons.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}
