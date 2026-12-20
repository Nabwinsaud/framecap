import AVFoundation

/// After recording, runs Apple's Voice Isolation (the FaceTime mic mode) over the microphone
/// track. Much stronger than the live filter: about 18 dB less background noise between words
/// in tests, with the voice untouched. Fast: two minutes of audio clean in about 1.5 s.
enum VoiceIsolation {
    enum IsolationError: Error { case unavailable, noTracks, renderFailed }

    private static let sampleRate = 48_000.0
    /// Voice Isolation delays its output by this much but reports 0 latency; measured on real recordings.
    static let delay: AVAudioFramePosition = 2704

    private static let component = AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: 0x766F_6973 /* 'vois' */,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)

    /// Writes `destination`: the video copied as-is, the mic (the last audio track) cleaned,
    /// and all audio mixed into one track.
    static func run(source: URL, destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard let video = try await asset.loadTracks(withMediaType: .video).first, let mic = audio.last else {
            throw IsolationError.noTracks
        }
        let temp = FileManager.default.temporaryDirectory
        let rawMic = temp.appendingPathComponent("\(UUID().uuidString).caf")
        let cleanMic = temp.appendingPathComponent("\(UUID().uuidString).caf")
        defer {
            try? FileManager.default.removeItem(at: rawMic)
            try? FileManager.default.removeItem(at: cleanMic)
        }
        try await extract(mic, of: asset, to: rawMic)
        try isolate(rawMic, to: cleanMic)

        let composition = AVMutableComposition()
        let whole = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
        for track in [video] + audio.dropLast() {
            try composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid)?
                .insertTimeRange(whole, of: track, at: .zero)
        }
        let cleanAsset = AVURLAsset(url: cleanMic)   // must outlive its track
        if let clean = try await cleanAsset.loadTracks(withMediaType: .audio).first {
            let cleanRange = try await clean.load(.timeRange)
            let micStart = try await mic.load(.timeRange).start
            try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)?
                .insertTimeRange(cleanRange, of: clean, at: micStart)
        }
        let hint = try await video.load(.formatDescriptions).first
        try await AudioMixdown.export(composition, audioMix: nil, to: destination, hint: hint)
    }

    /// Decodes one audio track to a 48 kHz mono float file.
    private static func extract(_ track: AVAssetTrack, of asset: AVAsset, to url: URL) async throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? IsolationError.renderFailed }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        while let sample = output.copyNextSampleBuffer() {
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { continue }
            buffer.frameLength = frames
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                               into: buffer.mutableAudioBufferList) == noErr
            else { throw IsolationError.renderFailed }
            try file.write(from: buffer)
        }
        guard reader.status == .completed else { throw reader.error ?? IsolationError.renderFailed }
    }

    /// Runs Voice Isolation offline over a file, as fast as the machine allows, and removes its delay.
    static func isolate(_ input: URL, to output: URL) throws {
        guard AudioComponentFindNext(nil, [component]) != nil else { throw IsolationError.unavailable }
        let source = try AVAudioFile(forReading: input)
        let format = source.processingFormat
        let engine = AVAudioEngine(), player = AVAudioPlayerNode()
        let isolation = AVAudioUnitEffect(audioComponentDescription: component)
        engine.attach(player)
        engine.attach(isolation)
        engine.connect(player, to: isolation, format: format)
        engine.connect(isolation, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start()
        defer { engine.stop() }
        player.scheduleFile(source, at: nil)
        player.play()

        let file = try AVAudioFile(forWriting: output, settings: format.settings)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            throw IsolationError.renderFailed
        }
        let total = source.length + delay   // render past the end so the last word isn't cut
        var skip = delay
        while engine.manualRenderingSampleTime < total {
            let frames = AVAudioFrameCount(min(total - engine.manualRenderingSampleTime, 4096))
            guard try engine.renderOffline(frames, to: buffer) == .success else { throw IsolationError.renderFailed }
            // Drop the first `delay` frames so the voice lines up with the video again.
            let drop = AVAudioFrameCount(min(skip, AVAudioFramePosition(buffer.frameLength)))
            skip -= AVAudioFramePosition(drop)
            guard drop < buffer.frameLength else { continue }
            if drop > 0, let samples = buffer.floatChannelData?[0] {
                samples.update(from: samples + Int(drop), count: Int(buffer.frameLength - drop))
                buffer.frameLength -= drop
            }
            try file.write(from: buffer)
        }
    }
}
