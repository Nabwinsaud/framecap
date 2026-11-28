# Framecap

[![Build](https://github.com/Nabwinsaud/framecap/actions/workflows/build.yml/badge.svg)](https://github.com/Nabwinsaud/framecap/actions/workflows/build.yml)

A free, open-source, native screen recorder for macOS. It's written in Swift with Apple frameworks only (ScreenCaptureKit, AVFoundation, SwiftUI): no Electron, no web views, no dependencies.

<p align="center"><img src="docs/screenshot.png" width="520" alt="Framecap's main window"></p>

<p align="center"><img src="docs/demo.gif" width="760" alt="A recording made with Framecap: native Retina resolution keeps code sharp"><br><sub>Recorded with Framecap at native resolution: text stays sharp.</sub></p>

## Features

- **Full Screen, Window or Area** capture. Area supports aspect presets: Free, 16:9, 9:16, 1:1 and 4:3.
- **Native resolution**, at 30 or 60 fps. Hardware HEVC encoding in Display P3, so Retina text stays sharp.
- **Camera bubble**: drag it anywhere. Circle or rounded, S/M/L, mirrored. Choose your camera, including an iPhone via Continuity Camera. Video Effects opens Center Stage, Portrait and Studio Light.
- **Clean audio**: microphone noise reduction (Apple voice processing), a mic picker and system audio. The final file gets a single mixed audio track, so it plays correctly everywhere.
- **Recording controls**: 3-2-1 countdown, a floating bar with timer, pause/resume, stop and discard, plus the global shortcut **⌥⌘R**.
- **Hides itself**: Framecap's own windows never appear in recordings, except the camera bubble.
- **Safe files**: quitting mid-recording saves the video, and fragmented writing keeps the file playable even after a crash.

Recordings are saved to `~/Movies/Framecap/`.

## Install

```sh
brew install --cask nabwinsaud/tap/framecap
```

If Homebrew says the tap isn't trusted, run `brew trust nabwinsaud/tap` first.

Or download `Framecap-<version>.zip` from [Releases](https://github.com/Nabwinsaud/framecap/releases), unzip it and move Framecap to Applications. Framecap isn't notarized yet, so macOS blocks the first launch of a manual download. Run this once to allow it:

```sh
xattr -dr com.apple.quarantine /Applications/Framecap.app
```

The Homebrew install does this for you.

## Requirements

macOS 15 or later. Universal app: Apple silicon and Intel.

## Build

**With Xcode:** open `Framecap.xcodeproj`. After changing `project.yml`, regenerate the project with `xcodegen` (`brew install xcodegen`). In Signing & Capabilities, choose your Team, then press Run.

**Without Xcode** (Command Line Tools only):

```sh
./build.sh install     # builds, copies to /Applications and launches
```

Run `./scripts/make-local-cert.sh` once first. It creates a local signing certificate, so macOS remembers Framecap's permissions across rebuilds; with an ad-hoc signature, every rebuild asks again. To sign with an Apple certificate instead: `SIGN_ID="Apple Development: …" ./build.sh install`.

To regenerate the app icon: `./scripts/make-icon.sh`.

## First run

1. Click **Start Recording**. macOS asks for **Screen & System Audio Recording** permission.
2. Turn on Framecap in System Settings, then quit Framecap and open it again.

## Check a recording

```sh
ffprobe -v error -show_entries stream=codec_name,width,height,avg_frame_rate,channels \
  -of compact "$(ls -t ~/Movies/Framecap/*.mov | head -1)"
```

## How it works

| Path | Role |
|---|---|
| `Framecap/Capture/Recorder.swift` | App state and recording flow: mode → filter/config → countdown → capture → finalize |
| `Framecap/Capture/CaptureEngine.swift` | `SCStream` → `AVAssetWriter` (HEVC + AAC). Handles pause/resume by shifting timestamps. |
| `Framecap/Capture/MicCapture.swift` | `AVAudioEngine` with voice processing, sending host-clock-stamped buffers |
| `Framecap/Capture/AudioMixdown.swift` | Merges the system and mic tracks into one. Video is copied, not re-encoded. |
| `Framecap/Camera/CameraBubble.swift` | Webcam window (`AVCaptureSession` + preview layer) |
| `Framecap/UI/` | Main window, control bar, countdown, area selector |

## License

MIT
