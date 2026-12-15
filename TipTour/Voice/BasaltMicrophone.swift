import AVFoundation
import RealtimeSpeech

@MainActor
final class BasaltMicrophone {
    private enum Packet: Sendable {
        case pcm(Data)
        case submit
    }

    private let engine = AVAudioEngine()
    private let channel = AsyncThrowingStream<Packet, Error>.makeStream(bufferingPolicy: .bufferingOldest(96))
    private var installed = false
    private(set) var adaptive = false
    private var consumer: Task<Void, Never>?

    func start(adaptive: Bool = false, receive: @escaping @MainActor (StreamingRecognizer.Event) -> Void,
               meter: @escaping @MainActor (CGFloat) -> Void,
               ready: @escaping @MainActor () -> Void,
               failure: @escaping @MainActor (Error) -> Void) throws {
        guard let directory = Bundle.main.url(forResource: "ParakeetEOU", withExtension: nil) else {
            throw VoiceFailure("Parakeet is missing. Turn off live transcription in Voice to use Whisper.")
        }
        self.adaptive = adaptive
        let stream = channel.stream
        consumer = Task { [weak self] in
            do {
                let recognizer = StreamingRecognizer(adaptive: adaptive)
                try await recognizer.load(directory: directory)
                try Task.checkCancellation()
                guard let self else { return }
                try self.openInput()
                ready()
                for try await packet in stream {
                    try Task.checkCancellation()
                    var events: [StreamingRecognizer.Event] = []
                    switch packet {
                    case .pcm(let data):
                        let samples = data.withUnsafeBytes { bytes in
                            bytes.bindMemory(to: Int16.self).map { Float($0) / 32768 }
                        }
                        let energy = samples.reduce(Float.zero) { $0 + $1 * $1 }
                        meter(CGFloat(sqrt(energy / Float(max(1, samples.count)))))
                        // AVAudioEngine can deliver larger buffers than requested.
                        // Keep energy detection and endpointing at 20 ms resolution.
                        for start in stride(from: 0, to: samples.count, by: 320) {
                            let end = min(start + 320, samples.count)
                            events += try await recognizer.accept(Array(samples[start..<end]))
                        }
                    case .submit:
                        events = try await recognizer.accept([], submit: true)
                    }
                    for event in events {
                        try Task.checkCancellation()
                        receive(event)
                    }
                }
            } catch {
                if !Task.isCancelled { failure(error) }
            }
        }
    }

    private func openInput() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            throw VoiceFailure("Choose a working microphone in System Settings.")
        }
        let continuation = channel.continuation
        // Confined to a single serial input tap.
        nonisolated(unsafe) let converter = BuddyPCM16AudioConverter(targetSampleRate: 16_000)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            guard let data = converter.convertToPCM16Data(from: buffer) else { return }
            if case .dropped = continuation.yield(.pcm(data)) {
                continuation.finish(throwing: VoiceFailure("Audio fell behind. Please start voice again."))
            }
        }
        installed = true
        engine.prepare()
        try engine.start()
    }

    func submit() { channel.continuation.yield(.submit) }

    func stop() {
        consumer?.cancel()
        consumer = nil
        if installed { engine.inputNode.removeTap(onBus: 0); installed = false }
        engine.stop()
        channel.continuation.finish()
    }
}
