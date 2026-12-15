import AppKit
import AVFoundation
import RealtimeSpeech

/// Pairs use identical 20 ms speech frames, targets, context and active model.
/// No live microphone, screen capture, pointer movement or desktop input.
@main struct PredictionBench {
    @MainActor static func main() async {
        do { try await run() }
        catch { FileHandle.standardError.write(Data("\(error)\n".utf8)); exit(1) }
    }

    static func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw VoiceFailure("Missing PCM buffer") }
        try file.read(into: audio)
        return Array(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength)))
            + [Float](repeating: 0, count: 8000)
    }

    @MainActor static func run() async throws {
        let args = CommandLine.arguments
        let directory = URL(fileURLWithPath: args[3])
        let cases = try String(contentsOf: directory.appendingPathComponent("cases"), encoding: .utf8)
            .split(separator: "\n").map { $0.split(separator: "|").map(String.init) }
        let tunnel = OneJevTunnel()
        defer { tunnel.stop() }
        let endpoint = try await tunnel.endpoint(for: args[1])
        _ = try await OneJevDecision.check(endpoint: endpoint)
        let comparingEndpoints = args.count > 6 && args[6] == "endpoint"
        let recognizer = StreamingRecognizer()
        let adaptive = StreamingRecognizer(adaptive: true)
        let directoryURL = URL(fileURLWithPath: args[2])
        try await recognizer.load(directory: directoryURL)
        if comparingEndpoints { try await adaptive.load(directory: directoryURL) }
        let image = LiveSmoke.grid()
        let initial = try await LiveSmoke.detect(image)
        let targets = initial.map {
            VoiceChoices.Candidate(id: $0.id, label: $0.label, source: $0.source, box: $0.normalizedBox2D)
        }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let out = URL(fileURLWithPath: args[4])
        try "pair,mode,order,controls,phrase,transcript,expected,actual,action,partial_requests,reuse,lead_ms,pause_ms,wait_ms,verification_ms,total_ms\n".write(to: out, atomically: true, encoding: .utf8)
        let handle = try FileHandle(forWritingTo: out)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let rounds = Int(args[5]) ?? 1
        for round in 0..<rounds {
            for (index, example) in cases.enumerated() {
                let speech = try samples(directory.appendingPathComponent("\(index+1).wav"))
                let pair = round * cases.count + index + 1
                let context = BasaltContext(summary: "app=Demo window=Trial \(pair) focus=AXButton cursor(y,x)=100,80")
                let modes = comparingEndpoints ? ["build6", "adaptive", "build7"] : ["build5", "baseline", "predictive"]
                let shift = (index + round) % modes.count
                var order = Array(modes[shift...] + modes[..<shift])
                if !round.isMultiple(of: 2) { order.reverse() }
                var timeline: [(Int, Int, StreamingRecognizer.Event)] = []
                for (position, mode) in order.enumerated() {
                    // Endpoint comparisons must decode identical PCM independently.
                    // Prediction comparisons share a transcript and the same update times.
                    if comparingEndpoints || position == 0 {
                        let decoder = comparingEndpoints && mode != "build6" ? adaptive : recognizer
                        if comparingEndpoints { await decoder.resetSession() }
                        timeline.removeAll()
                        for offset in stride(from: 0, to: speech.count, by: 320) {
                            let end = min(offset + 320, speech.count)
                            let chunk = Array(speech[offset..<end])
                            let began = ContinuousClock.now
                            let events = try await decoder.accept(chunk)
                            let processing = Int(began.duration(to: .now) / .milliseconds(1))
                            for event in events {
                                timeline.append((end / 16 + processing, processing, event))
                            }
                        }
                    }
                    let predictive = comparingEndpoints || mode == "predictive"
                    let controls = mode == "build5" ? targets : OneJevDecision.distinctControls(targets)
                    let turn = UUID()
                    let prediction = OneJevPrediction()
                    func input(_ text: String) throws -> OneJevPrediction.Input {
                        .init(turn: turn, pid: 1, display: frame,
                              choices: try VoiceChoices(transcript: text, candidates: controls), context: context)
                    }
                    var lastLaunch: ContinuousClock.Instant?
                    var finals = 0
                    // Skip only the idle time before any inference could start.
                    // Keep all subsequent partial, final and verification timing intact.
                    let firstRequest = timeline.first { _, _, event in
                        if case .partial(let text) = event { return OneJevPrediction.eligible(text) }
                        return false
                    }
                    let skip = comparingEndpoints ? max(0, (firstRequest?.0 ?? 0) - 40) : 0
                    let origin = ContinuousClock.now.advanced(by: .milliseconds(-skip))
                    for (time, processing, event) in timeline {
                        let arrival = origin.advanced(by: .milliseconds(time))
                        try await Task.sleep(until: arrival, clock: .continuous)
                        switch event {
                        case .began, .idle: prediction.reset()
                        case .partial(let text):
                            guard predictive else { continue }
                            prediction.revise(text)
                            if OneJevPrediction.eligible(text) {
                                prediction.offer(try input(text), localGuidance: mode == "build7") { candidate in
                                    lastLaunch = .now
                                    return try await OneJevDecision.evaluate(candidate.choices, endpoint: endpoint, context: candidate.context)
                                }
                            }
                        case let .final(text, silence):
                            finals += 1
                            let start = ContinuousClock.now
                            prediction.revise(text)
                            let final = try input(text)
                            var target = "none", action = "none", wait = 0, check = 0
                            do {
                                if mode != "build5" && OneJevPrediction.hasCorrection(text) {
                                    prediction.revise("")
                                    throw VoiceFailure("No clear match. Please repeat the intended action.")
                                }
                                let decision: VoiceDecision
                                if mode == "build7", let local = OneJevPrediction.exactGuidance(final.choices) {
                                    decision = local
                                } else if let cached = try await prediction.consume(final) { decision = cached }
                                else { decision = try await OneJevDecision.choose(final.choices, endpoint: endpoint, context: context) }
                                let recheck = ContinuousClock.now
                                wait = Int(start.duration(to: recheck) / .milliseconds(1))
                                let id = try final.choices.targetID(for: decision)
                                guard let prior = initial.first(where: { $0.id == id }) else { throw VoiceFailure("Invalid ID") }
                                let fresh = try await LiveSmoke.detect(image)
                                guard fresh.contains(where: {
                                    LocalTargetContinuity.matches(label: $0.label, source: $0.source, box: $0.globalBox, display: $0.displayFrame,
                                        previousLabel: prior.label, previousSource: prior.source, previousBox: prior.globalBox, previousDisplay: prior.displayFrame)
                                }) else { throw VoiceFailure("Target moved") }
                                check = Int(recheck.duration(to: .now) / .milliseconds(1))
                                target = prior.label
                                action = decision.action.rawValue
                            } catch let error as VoiceFailure where error.localizedDescription.hasPrefix("No clear match") {
                                wait = Int(start.duration(to: .now) / .milliseconds(1))
                            }
                            let total = silence + processing + Int(arrival.duration(to: .now) / .milliseconds(1))
                            let local = mode == "build7" && OneJevPrediction.exactGuidance(final.choices) != nil
                            let hit = local ? "local" : prediction.hit?.rawValue ?? "none"
                            let lead = prediction.hit == nil ? 0 : Int((lastLaunch ?? start).duration(to: start) / .milliseconds(1))
                            let row = [String(pair), mode, String(position + 1), String(controls.count), example[1], text, example[0], target, action,
                                       String(prediction.sent), hit, String(lead), String(silence), String(wait), String(check), String(total)]
                            let line = row.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
                            try handle.write(contentsOf: Data((line + "\n").utf8))
                            prediction.reset()
                        }
                    }
                    guard finals == 1 else { throw VoiceFailure("Expected one final in pair \(pair), got \(finals)") }
                }
            }
        }
    }
}
