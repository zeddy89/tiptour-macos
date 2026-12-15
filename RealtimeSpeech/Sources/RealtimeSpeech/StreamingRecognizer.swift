import AVFoundation
import FluidAudio

/// Feed mono 16 kHz frames in order. Each instance owns one cancellable voice session.
public actor StreamingRecognizer {
    public enum Event: Equatable, Sendable {
        case began
        case partial(String)
        case final(String, silenceMS: Int)
        case idle
    }

    private let model = StreamingEouAsrManager(chunkSize: .ms160, eouDebounceMs: 0)
    private var sinceTranscript = 0
    private var elapsed = 0
    private var lastVoice = 0
    private var voiced = 0
    private var speaking = false
    private var hypothesis = ""
    private var noise: Float = 0.002

    public init() {}

    public func load(directory: URL) async throws {
        try await model.loadModels(from: directory)
        await model.reset()
    }

    public func accept(_ samples: [Float], submit: Bool = false) async throws -> [Event] {
        try Task.checkCancellation()
        var events: [Event] = []
        if !samples.isEmpty {
            let power = (samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
            elapsed += samples.count
            sinceTranscript += samples.count
            if power > max(0.009, min(0.035, noise * 3.5)) {
                if elapsed - lastVoice > 3200 { voiced = 0 }
                lastVoice = elapsed
                voiced += samples.count
                if !speaking && voiced >= 960 {
                    speaking = true
                    events.append(.began)
                }
            } else if !speaking {
                noise = 0.96 * noise + 0.04 * power
            }
            guard let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = buffer.floatChannelData?[0] else { throw CocoaError(.coderInvalidValue) }
            buffer.frameLength = buffer.frameCapacity
            channel.update(from: samples, count: samples.count)
            _ = try await model.process(audioBuffer: buffer)
            let partial = await model.getPartialTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
            if !partial.isEmpty, partial != hypothesis {
                if !speaking { speaking = true; lastVoice = elapsed; events.append(.began) }
                hypothesis = partial
                events.append(.partial(partial))
            }
        }
        let silence = (elapsed - lastVoice) / 16
        let detected = await model.eouDetected
        // Bound turn latency when EOU is missing, but allow a short pause mid-phrase.
        if sinceTranscript >= 480_000 {
            events.append(.idle)
            sinceTranscript = 0
            await reset()
        } else if submit || (speaking && ((detected && silence >= 160) || silence >= 320)) {
            let final = try await model.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            if !final.isEmpty {
                if !speaking { events.append(.began) }
                sinceTranscript = 0
                events.append(.final(final, silenceMS: silence))
            } else if speaking {
                events.append(.partial(""))
            }
            await reset()
        } else if detected && !speaking {
            try await model.rearm(keepTranscript: false)
        }
        return events
    }

    private func reset() async {
        await model.reset()
        elapsed = 0
        lastVoice = 0
        voiced = 0
        speaking = false
        hypothesis = ""
    }
}
