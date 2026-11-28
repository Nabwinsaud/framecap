import AVFoundation
import ScreenCaptureKit

/// One recording session: ScreenCaptureKit frames + system audio + microphone,
/// encoded in real time (hardware HEVC + AAC) by AVAssetWriter.
///
/// Threading: all writer state is touched only on `queue`. ScreenCaptureKit delivers
/// samples on that queue directly; microphone buffers are hopped onto it.
final class CaptureEngine: NSObject, @unchecked Sendable {
    struct Options: Sendable {
        var url: URL
        var width: Int
        var height: Int
        var fps: Int
        var systemAudio: Bool
        var mic: MicCapture.Options?
    }

    enum EngineError: LocalizedError {
        case noFrames, writerFailed
        var errorDescription: String? {
            switch self {
            case .noFrames: "Nothing was recorded."
            case .writerFailed: "Couldn't write the video file."
            }
        }
    }

    /// Called when the system stops the stream (e.g. "Stop Sharing" in the menu bar).
    var onStreamStopped: (@Sendable (Error) -> Void)?
    var hasTwoAudioTracks: Bool { systemInput != nil && micInput != nil }

    private let queue = DispatchQueue(label: "Framecap.capture", qos: .userInteractive)
    private let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let systemInput: AVAssetWriterInput?
    private let micInput: AVAssetWriterInput?
    private let mic: MicCapture?
    private var stream: SCStream?

    // Queue-only state.
    private var sessionStart: CMTime?
    private var paused = false
    private var pauseBegan = CMTime.invalid
    private var resumedAt = CMTime.invalid
    private var offset = CMTime.zero   // total paused time, subtracted from every timestamp

    init(filter: SCContentFilter, config: SCStreamConfiguration, options: Options) throws {
        url = options.url
        writer = try AVAssetWriter(outputURL: options.url, fileType: .mov)
        // Fragments keep the file playable even if the app dies mid-recording.
        writer.movieFragmentInterval = CMTime(seconds: 10, preferredTimescale: 600)

        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: Self.videoSettings(options))
        videoInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)

        if options.systemAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioSettings(channels: 2, bitRate: 192_000))
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            systemInput = input
        } else {
            systemInput = nil
        }

        if let micOptions = options.mic {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: Self.audioSettings(channels: 1, bitRate: 128_000))
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            micInput = input
            mic = MicCapture(options: micOptions)
        } else {
            micInput = nil
            mic = nil
        }

        super.init()
        stream = SCStream(filter: filter, configuration: config, delegate: self)
    }

    func start() async throws {
        guard let stream else { return }
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if systemInput != nil {
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        }
        guard writer.startWriting() else { throw writer.error ?? EngineError.writerFailed }

        if let mic {
            mic.onBuffer = { [weak self] buffer in
                guard let self else { return }
                nonisolated(unsafe) let buffer = buffer
                self.queue.async { self.append(buffer, to: self.micInput) }
            }
            try mic.start()
        }
        do {
            try await stream.startCapture()
        } catch {
            mic?.stop()
            queue.sync { if writer.status == .writing { writer.cancelWriting() } }
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func setPaused(_ pause: Bool) {
        queue.async { [self] in
            guard pause != paused else { return }
            let now = CMClockGetTime(CMClockGetHostTimeClock())
            if pause {
                pauseBegan = now
            } else {
                offset = offset + (now - pauseBegan)
                resumedAt = now
            }
            paused = pause
        }
    }

    /// Stops capture and finishes the file. Returns its URL.
    func stop() async throws -> URL {
        if let stream { try? await stream.stopCapture() }   // fails harmlessly if the system already stopped it
        mic?.stop()

        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard sessionStart != nil, writer.status == .writing else {
                    if writer.status == .writing { writer.cancelWriting() }
                    try? FileManager.default.removeItem(at: url)
                    continuation.resume(throwing: writer.error ?? EngineError.noFrames)
                    return
                }
                let end = paused ? pauseBegan : CMClockGetTime(CMClockGetHostTimeClock())
                writer.endSession(atSourceTime: end - offset)   // last frame holds until the real end
                videoInput.markAsFinished()
                systemInput?.markAsFinished()
                micInput?.markAsFinished()
                writer.finishWriting { [self] in
                    if writer.status == .completed {
                        continuation.resume(returning: url)
                    } else {
                        continuation.resume(throwing: writer.error ?? EngineError.writerFailed)
                    }
                }
            }
        }
    }

    // MARK: - Writing (queue only)

    private func append(_ buffer: CMSampleBuffer, to input: AVAssetWriterInput?, isVideo: Bool = false) {
        guard let input, writer.status == .writing, !paused, buffer.isValid else { return }
        let pts = buffer.presentationTimeStamp
        if resumedAt.isValid, pts >= pauseBegan, pts < resumedAt { return }   // captured while paused

        let time = pts - offset
        if sessionStart == nil {
            guard isVideo else { return }   // the file starts on the first video frame
            writer.startSession(atSourceTime: time)
            sessionStart = time
        }
        guard let start = sessionStart, time >= start, input.isReadyForMoreMediaData else { return }

        if offset == .zero {
            input.append(buffer)
        } else if let shifted = Self.shift(buffer, by: offset) {
            input.append(shifted)
        }
    }

    private static func shift(_ buffer: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
        CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        for i in timing.indices {
            timing[i].presentationTimeStamp = timing[i].presentationTimeStamp - offset
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = timing[i].decodeTimeStamp - offset }
        }
        var shifted: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: buffer,
                                              sampleTimingEntryCount: count, sampleTimingArray: &timing,
                                              sampleBufferOut: &shifted)
        return shifted
    }

    // MARK: - Encoder settings

    private static func videoSettings(_ o: Options) -> [String: Any] {
        // ~0.1 bit per pixel per frame: crisp text at sane file sizes (≈30 Mbps for 2560×1664@60).
        let bitRate = min(80_000_000, max(6_000_000, Int(Double(o.width * o.height * o.fps) * 0.1)))
        return [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: o.width,
            AVVideoHeightKey: o.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoExpectedSourceFrameRateKey: o.fps,
                AVVideoMaxKeyFrameIntervalKey: o.fps * 2,
                AVVideoAllowFrameReorderingKey: false,
            ],
        ]
    }

    private static func audioSettings(channels: Int, bitRate: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC,
         AVSampleRateKey: 48_000,
         AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: bitRate]
    }
}

extension CaptureEngine: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen:
            // Only complete frames carry pixels; idle frames mean "nothing changed".
            guard let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete
            else { return }
            append(buffer, to: videoInput, isVideo: true)
        case .audio:
            append(buffer, to: systemInput)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamStopped?(error)
    }
}
