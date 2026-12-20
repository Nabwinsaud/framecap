# Changelog

## 0.2.3

- Releases are now signed with one fixed certificate, so macOS keeps the Screen Recording, Camera and Microphone permissions across updates. You need to allow them one last time after installing 0.2.3.

## 0.2.2

- The camera bubble moves out of the way: when your pointer rests on it, it slides to the other side of the screen. A quick pass doesn't trigger it, so you can still drag it.
- Auto-framing (Center Stage) keeps your face centered on cameras that support it.
- Blur background shows whether Portrait is on and opens the macOS Video Effects panel to turn it on.
- Camera quality: 720p or 1080p (default).

## 0.2.1

- Clip is now called **Framecap**. The app, the repository and the Homebrew cask (`nabwinsaud/tap/framecap`) use the new name, and recordings go to `~/Movies/Framecap/`. The bundle ID changed, so macOS asks for permissions once more.
- Recording file names always use a 24-hour time, even when the system uses a 12-hour clock.

## 0.2.0 (first public release)

- Full Screen, Window and Area capture. Area is placed after pressing Record: drag to move, drag corners to resize, ratio presets 16:9, 9:16, 1:1 and 4:3.
- Native-resolution HEVC at 30 or 60 fps, in Display P3.
- Camera bubble with Square, Circle and Rectangle shapes, three sizes, and mirroring. Supports Continuity Camera and the macOS video effects (Center Stage, Portrait).
- Microphone with noise reduction, a mic picker, and system audio, merged into one track in the final video.
- 3-2-1 countdown, a floating control bar (pause, resume, stop, discard) and the global shortcut ⌥⌘R.
- Clip's own windows never appear in recordings. Quitting mid-recording saves the video.
