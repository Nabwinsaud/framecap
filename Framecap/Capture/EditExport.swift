import AVFoundation

/// Saves an edited copy of a recording: trimmed, optionally with background music.
/// The video is copied as-is (no quality loss); only the audio is mixed again.
enum EditExport {
    struct Settings: Sendable {
        var start: Double            // seconds
        var end: Double
        var music: URL?
        var musicVolume: Float = 0.2   // quiet enough that your voice stays on top
    }

    static func run(source: URL, _ settings: Settings, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let range = CMTimeRange(start: CMTime(seconds: settings.start, preferredTimescale: 600),
                                end: CMTime(seconds: settings.end, preferredTimescale: 600))
        let composition = AVMutableComposition()
        var hint: CMFormatDescription?

        for type in [AVMediaType.video, .audio] {
            for track in try await asset.loadTracks(withMediaType: type) {
                if type == .video, hint == nil { hint = try await track.load(.formatDescriptions).first }
                let copy = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
                try copy?.insertTimeRange(range, of: track, at: .zero)
            }
        }

        var audioMix: AVMutableAudioMix?
        let songAsset = settings.music.map { AVURLAsset(url: $0) }   // must outlive its track, or inserting fails (-12780)
        if let songAsset,
           let song = try await songAsset.loadTracks(withMediaType: .audio).first,
           let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let songLength = try await song.load(.timeRange).duration
            // Loop the song until it covers the whole video.
            var at = CMTime.zero
            while songLength > .zero && at < range.duration {
                let length = CMTimeMinimum(songLength, range.duration - at)
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: song, at: at)
                at = at + length
            }
            let volume = AVMutableAudioMixInputParameters(track: track)
            volume.setVolume(settings.musicVolume, at: .zero)
            let fade = CMTimeMinimum(CMTime(seconds: 2, preferredTimescale: 600), range.duration)
            volume.setVolumeRamp(fromStartVolume: settings.musicVolume, toEndVolume: 0,
                                 timeRange: CMTimeRange(start: range.duration - fade, duration: fade))
            audioMix = AVMutableAudioMix()
            audioMix?.inputParameters = [volume]
        }

        try await AudioMixdown.export(composition, audioMix: audioMix, to: destination, hint: hint)
    }
}
