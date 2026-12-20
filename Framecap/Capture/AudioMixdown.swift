import AVFoundation

/// Merges the system-audio and microphone tracks into one stereo track, because many
/// players and sites (YouTube, Slack, browsers) only play the first audio track.
/// Video is copied without re-encoding, so this takes seconds even for long recordings.
enum AudioMixdown {
    enum MixError: LocalizedError {
        case nothingToMix, failed
        var errorDescription: String? { "Couldn't merge the audio tracks." }
    }

    static func run(source: URL, destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let video = videoTracks.first, audioTracks.count > 1 else { throw MixError.nothingToMix }
        let hint = try await video.load(.formatDescriptions).first

        let job = try Job(asset: asset, video: video, hint: hint, audio: audioTracks, audioMix: nil, destination: destination)
        try await job.run()
    }

    /// Same copy-the-video, mix-the-audio pass for any asset, such as a trimmed composition
    /// with a music track. The audio mix sets the music volume.
    static func export(_ asset: AVAsset, audioMix: AVAudioMix?, to destination: URL, hint: CMFormatDescription?) async throws {
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw MixError.nothingToMix }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let job = try Job(asset: asset, video: video, hint: hint, audio: audio, audioMix: audioMix, destination: destination)
        try await job.run()
    }

    private final class Job: @unchecked Sendable {
        private let reader: AVAssetReader
        private let writer: AVAssetWriter
        private let pairs: [(AVAssetReaderOutput, AVAssetWriterInput)]
        private let queue = DispatchQueue(label: "Framecap.mixdown")
        private var finished: [Bool]   // queue only

        init(asset: AVAsset, video: AVAssetTrack, hint: CMFormatDescription?,
             audio: [AVAssetTrack], audioMix: AVAudioMix?, destination: URL) throws {
            reader = try AVAssetReader(asset: asset)
            writer = try AVAssetWriter(outputURL: destination, fileType: .mov)

            let videoOut = AVAssetReaderTrackOutput(track: video, outputSettings: nil)
            videoOut.alwaysCopiesSampleData = false
            let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: hint)

            reader.add(videoOut)
            writer.add(videoIn)
            guard !audio.isEmpty else {   // a recording without sound: video only
                pairs = [(videoOut, videoIn)]
                finished = [false]
                return
            }

            let audioOut = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
            ])
            let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000,
            ])
            audioOut.audioMix = audioMix

            reader.add(audioOut)
            writer.add(audioIn)
            pairs = [(videoOut, videoIn), (audioOut, audioIn)]
            finished = [false, false]
        }

        func run() async throws {
            guard reader.startReading() else { throw reader.error ?? MixError.failed }
            guard writer.startWriting() else { throw writer.error ?? MixError.failed }
            writer.startSession(atSourceTime: .zero)

            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let group = DispatchGroup()
                for index in pairs.indices {
                    group.enter()
                    pairs[index].1.requestMediaDataWhenReady(on: queue) { [self] in
                        drain(index, group)
                    }
                }
                group.notify(queue: queue) { [self] in
                    if reader.status == .failed {
                        writer.cancelWriting()
                        continuation.resume(throwing: reader.error ?? MixError.failed)
                        return
                    }
                    writer.finishWriting { [self] in
                        if writer.status == .completed {
                            continuation.resume()
                        } else {
                            continuation.resume(throwing: writer.error ?? MixError.failed)
                        }
                    }
                }
            }
        }

        private func drain(_ index: Int, _ group: DispatchGroup) {
            let (output, input) = pairs[index]
            while !finished[index], input.isReadyForMoreMediaData {
                if let sample = output.copyNextSampleBuffer(), input.append(sample) { continue }
                finished[index] = true
                input.markAsFinished()
                group.leave()
            }
        }
    }
}
