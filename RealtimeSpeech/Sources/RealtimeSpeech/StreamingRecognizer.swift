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

    private let adaptive: Bool
    private var lastRevision = 0
    private var quietSamples = 0
    private var guidance = false
    private var heldBoundary = false
    private var earlyFinal = false
    private var resumed = false
    private var replay: [Float] = []
    private var needsReplay = false
    private static let replayLimit = 6 * 16_000
    // Prime one encoder chunk plus its overlap. A cold decoder can lose the
    // first word, including "don't". This never advances the microphone clock.
    private static let leadIn = [Float](repeating: 0, count: 2560 + 1280)

    public init(adaptive: Bool = false) {
        self.adaptive = adaptive
    }

    // Only direct requests for guidance can end early. A continuation must never
    // turn an interrupted question into an independent click or dictation command.
    private static func hasGuidancePrefix(_ text: String) -> Bool {
        let prefix = text.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(2).joined(separator: " ")
        return ["where is", "where are", "show me", "point to", "how do", "how can"].contains(prefix)
    }

    static func isGuidance(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
        guard words.count >= 3, let last = words.last, last.count >= 3 else { return false }
        guard hasGuidancePrefix(text),
              !words.contains(where: { ["no", "actually", "instead", "scratch", "never", "not", "don", "cancel", "stop", "then", "and", "or"].contains($0) })
        else { return false }
        return !["the", "this", "that", "these", "those", "for", "from", "with", "into", "under", "near",
                 "next", "want", "need", "can", "how", "where", "which", "what", "please", "click", "open",
                 "find", "select", "press", "right", "left", "new", "other", "first", "last", "but", "umm"].contains(last)
    }

    static func canEndGuidance(silence: Int, stable: Int, quiet: Int) -> Bool {
        silence >= 140 && stable >= 60 && quiet >= 100
    }

    private func feed(_ samples: [Float]) async throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw CocoaError(.coderInvalidValue) }
        buffer.frameLength = buffer.frameCapacity
        channel.update(from: samples, count: samples.count)
        _ = try await model.process(audioBuffer: buffer)
    }

    public func load(directory: URL) async throws {
        try await model.loadModels(from: directory)
        await resetSession()
    }

    public func resetSession() async {
        noise = 0.002
        sinceTranscript = 0
        await reset()
    }

    public func accept(_ samples: [Float], submit: Bool = false) async throws -> [Event] {
        try Task.checkCancellation()
        var events: [Event] = []
        if needsReplay {
            needsReplay = false
            await model.reset()
            try await feed(Self.leadIn)
            try await feed(replay)
            if await model.eouDetected { try await model.rearm(keepTranscript: true) }
            replay.removeAll()
        }
        if !samples.isEmpty {
            if adaptive && elapsed == 0 { try await feed(Self.leadIn) }
            let power = (samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
            elapsed += samples.count
            sinceTranscript += samples.count
            let threshold = max(0.009, min(0.035, noise * 3.5))
            if adaptive {
                quietSamples = power < threshold * 0.5 ? quietSamples + samples.count : 0
                if !resumed && (earlyFinal || replay.count <= Self.replayLimit) {
                    replay.append(contentsOf: samples)
                    if !speaking && replay.count > 8000 { replay.removeFirst(replay.count - 8000) }
                }
                if earlyFinal {
                    // Keep the original turn recoverable until the old 320 ms boundary.
                    // Cancel a pending pointer before spending time replaying the prefix.
                    if power > threshold {
                        lastVoice = elapsed
                        earlyFinal = false
                        resumed = true
                        needsReplay = true
                        return [.began]
                    }
                    if submit || elapsed - lastVoice >= 5120 { await reset() }
                    return []
                }
            }
            if power > threshold {
                if heldBoundary {
                    // A model boundary inside a command must not swallow the correction.
                    try await model.rearm(keepTranscript: true)
                    heldBoundary = false
                }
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
            try await feed(samples)
            let partial = await model.getPartialTranscript().trimmingCharacters(in: .whitespacesAndNewlines)
            if !partial.isEmpty, partial != hypothesis {
                if !speaking { speaking = true; lastVoice = elapsed; events.append(.began) }
                hypothesis = partial
                lastRevision = elapsed
                guidance = adaptive && Self.isGuidance(partial)
                events.append(.partial(partial))
            }
        }
        if earlyFinal && submit { await reset(); return [] }
        let silence = (elapsed - lastVoice) / 16
        let detected = await model.eouDetected
        // Give commands the full correction window even if the decoder predicts
        // an earlier boundary. Stop and explicit submission need no extra wait.
        let stop = detected && ["stop", "cancel", "stop listening", "stop tiptour", "never mind", "nevermind"].contains(hypothesis.lowercased())
        let modelEnd = detected && silence >= 160
        heldBoundary = adaptive && modelEnd && !stop && !resumed
        if sinceTranscript >= 480_000 {
            events.append(.idle)
            sinceTranscript = 0
            await reset()
        } else if submit || (speaking && (silence >= 320 || (modelEnd && (!adaptive || stop)))) {
            let final = try await model.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            if resumed && !Self.hasGuidancePrefix(final) {
                events.append(.partial(""))
            } else if !final.isEmpty {
                if !speaking { events.append(.began) }
                sinceTranscript = 0
                events.append(.final(final, silenceMS: silence))
            } else if speaking {
                events.append(.partial(""))
            }
            await reset()
        } else if speaking && guidance && !resumed && replay.count <= Self.replayLimit &&
                    Self.canEndGuidance(silence: silence, stable: (elapsed - lastRevision) / 16,
                                        quiet: quietSamples / 16) {
            let final = try await model.finish().trimmingCharacters(in: .whitespacesAndNewlines)
            if final == hypothesis {
                earlyFinal = true
                sinceTranscript = 0
                events.append(.final(final, silenceMS: silence))
            } else {
                // Finishing a padded audio chunk can reveal a suffix. Restore the decoder
                // and let the normal endpoint resolve this turn without guessing.
                needsReplay = true
                resumed = true
            }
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
        lastRevision = 0
        quietSamples = 0
        guidance = false
        heldBoundary = false
        earlyFinal = false
        resumed = false
        needsReplay = false
        replay.removeAll()
    }
}
