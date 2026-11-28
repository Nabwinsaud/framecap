import AVFoundation
import CoreAudio

/// Microphone through Apple's voice processing (noise suppression, like FaceTime),
/// delivered as 48 kHz mono sample buffers stamped on the host clock, the same
/// clock ScreenCaptureKit uses, so voice and video stay in sync.
final class MicCapture: @unchecked Sendable {
    struct Options: Sendable {
        var deviceUID: String?      // nil = system default input
        var noiseReduction: Bool
    }

    enum MicError: LocalizedError {
        case unavailable
        var errorDescription: String? { "The microphone isn't available." }
    }

    var onBuffer: (@Sendable (CMSampleBuffer) -> Void)?

    private let options: Options
    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    // Touched only on the audio tap thread.
    private var converter: AVAudioConverter?
    private var nextPTS: CMTime?

    init(options: Options) {
        self.options = options
    }

    func start() throws {
        let input = engine.inputNode
        if let uid = options.deviceUID, let id = Self.deviceID(uid: uid) {
            try? input.auAudioUnit.setDeviceID(id)
        }
        if options.noiseReduction {
            try input.setVoiceProcessingEnabled(true)
            // Don't turn down other audio (and thus the recorded system audio) while we listen.
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }

        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: format)
        else { throw MicError.unavailable }
        converter.channelMap = [0]   // voice processing puts the cleaned voice on channel 0
        self.converter = converter

        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, time in
            self?.process(buffer, at: time)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func process(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard let converter else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }

        // The converter calls back synchronously; hand it this one buffer, then "no data now".
        let source = OneShot(buffer)
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            guard let buffer = source.take() else {
                status.pointee = .noDataNow
                return nil
            }
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, output.frameLength > 0 else { return }

        // Continuous timestamps; re-sync to the host clock only if we drift > 50 ms.
        let host = time.isHostTimeValid
            ? CMClockMakeHostTimeFromSystemUnits(time.hostTime)
            : CMClockGetTime(CMClockGetHostTimeClock())
        var pts = nextPTS ?? host
        if abs((host - pts).seconds) > 0.05 { pts = host }
        nextPTS = pts + CMTime(value: CMTimeValue(output.frameLength), timescale: 48_000)

        if let sample = Self.sampleBuffer(from: output, at: pts) {
            onBuffer?(sample)
        }
    }

    private static func sampleBuffer(from buffer: AVAudioPCMBuffer, at pts: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
                                   makeDataReadyCallback: nil, refcon: nil,
                                   formatDescription: buffer.format.formatDescription,
                                   sampleCount: CMItemCount(buffer.frameLength),
                                   sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                   sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                   sampleBufferOut: &sample) == noErr,
              let sample,
              CMSampleBufferSetDataBufferFromAudioBufferList(sample, blockBufferAllocator: kCFAllocatorDefault,
                                                             blockBufferMemoryAllocator: kCFAllocatorDefault,
                                                             flags: 0, bufferList: buffer.audioBufferList) == noErr
        else { return nil }
        return sample
    }

    private final class OneShot: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? { defer { buffer = nil }; return buffer }
    }

    /// AVCaptureDevice.uniqueID for audio devices is the Core Audio device UID.
    private static func deviceID(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        let cfUID = uid as CFString
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: cfUID) { uidPointer in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), uidPointer, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }
}
