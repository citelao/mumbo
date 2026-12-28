import AVFoundation

/// Hands over what the microphone hears, 10 ms at a time.
final class Microphone {
    static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    static let frameSamples = 480 // 10 ms

    private let queue = DispatchQueue(label: "Microphone")
    private var waiting: [Float] = [] // less than a frame; only used on `queue`
    private let onFrame: ([Float]) -> Void

    /// `onFrame` is called on a background queue.
    init(onFrame: @escaping ([Float]) -> Void) {
        self.onFrame = onFrame
    }

    /// Uses the engine that plays the voices, so that the system can remove them from what the
    /// microphone hears. Call this before connecting anything else, as it changes the formats.
    func attach(to engine: AVAudioEngine) throws {
        try engine.inputNode.setVoiceProcessingEnabled(true)

        let sink = AVAudioSinkNode { [weak self, queue] _, frameCount, buffers in
            // This is the audio thread, so only copy. (Copying allocates, which it ideally wouldn't.)
            let samples = UnsafeBufferPointer(
                start: buffers.pointee.mBuffers.mData?.assumingMemoryBound(to: Float.self), count: Int(frameCount))
            let copy = Array(samples)
            queue.async { self?.add(copy) }
            return noErr
        }
        engine.attach(sink)
        // Voice processing converts to our format, whatever the hardware uses. It needs both ends to match.
        engine.connect(engine.inputNode, to: sink, format: Self.format)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: Self.format)
    }

    /// Splits whatever size the system gives us into frames. (Tests use this.)
    func add(_ samples: [Float]) {
        waiting += samples
        while waiting.count >= Self.frameSamples {
            onFrame(Array(waiting.prefix(Self.frameSamples)))
            waiting.removeFirst(Self.frameSamples)
        }
    }
}
