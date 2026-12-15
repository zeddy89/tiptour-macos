import AVFoundation
import Testing
@testable import RealtimeSpeech

@Test func streamingTurns() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let recognizer = StreamingRecognizer()
    try await recognizer.load(directory: root.appendingPathComponent(".build/speech/ParakeetEOU"))
    for expected in ["print", "scroll", "stop"] {
        let url = root.appendingPathComponent(".build/speech/test-\(expected).wav")
        let file = try AVAudioFile(forReading: url)
        let audio = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: audio)
        let samples = Array(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength))) + [Float](repeating: 0, count: 16_000)
        var began = 0
        var partials = [String]()
        var finals = [String]()
        for start in stride(from: 0, to: samples.count, by: 320) {
            for event in try await recognizer.accept(Array(samples[start..<min(start+320, samples.count)])) {
                if event == .began { began += 1 }
                if case .partial(let text) = event { partials.append(text) }
                if case .final(let text, let silence) = event {
                    print("Turn", text, silence, "ms", partials.count, "updates")
                    finals.append(text.lowercased())
                }
            }
        }
        #expect(began == 1)
        #expect(!partials.isEmpty)
        #expect(finals.count == 1)
        #expect(finals.first?.contains(expected) == true)
    }
    var idle = 0
    for _ in 0..<300 {
        let events = try await recognizer.accept([Float](repeating: 0, count: 1600))
        if events.contains(.idle) { idle += 1 }
        #expect(!events.contains(.began))
    }
    #expect(idle == 1)
}

@Test func guidanceRequiresStableWordsAndQuietAudio() {
    for text in ["Where is Undo?", "Show me where to print", "Point to the address bar"] {
        #expect(StreamingRecognizer.isGuidance(text))
    }
    for text in ["Where is", "Where is the", "Show me how to", "Where is print actually save",
                 "Show me print, no, undo", "Where is save and click it", "Where is the first",
                 "Click Print", "Type where is print", "Open Notes", "Stop listening", "Don't click save"] {
        #expect(!StreamingRecognizer.isGuidance(text))
    }
    #expect(StreamingRecognizer.canEndGuidance(silence: 140, stable: 60, quiet: 100))
    #expect(!StreamingRecognizer.canEndGuidance(silence: 120, stable: 200, quiet: 120))
    #expect(!StreamingRecognizer.canEndGuidance(silence: 200, stable: 40, quiet: 200))
    #expect(!StreamingRecognizer.canEndGuidance(silence: 200, stable: 180, quiet: 80))
}

private func speechFixture(_ name: String) throws -> [Float] {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let file = try AVAudioFile(forReading: root.appendingPathComponent(".build/speech/test-\(name).wav"))
    let audio = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: audio)
    let samples = Array(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength)))
    let first = try #require(samples.firstIndex { abs($0) > 0.02 })
    let last = try #require(samples.lastIndex { abs($0) > 0.02 })
    return Array(samples[first...last])
}

@Test func comparePauseHandling() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let directory = root.appendingPathComponent(".build/speech/ParakeetEOU")
    let baseline = StreamingRecognizer()
    let adaptive = StreamingRecognizer(adaptive: true)
    try await baseline.load(directory: directory)
    try await adaptive.load(directory: directory)
    func decode(_ recognizer: StreamingRecognizer, _ audio: [Float]) async throws -> [StreamingRecognizer.Event] {
        await recognizer.resetSession()
        var events: [StreamingRecognizer.Event] = []
        let samples = [Float](repeating: 0, count: 3200) + audio + [Float](repeating: 0, count: 9600)
        for offset in stride(from: 0, to: samples.count, by: 320) {
            events += try await recognizer.accept(Array(samples[offset..<min(offset + 320, samples.count)]))
        }
        return events.filter {
            if case .partial(let text) = $0 { return text.isEmpty }
            return true
        }
    }
    for fixture in ["print", "scroll", "stop", "dictation", "activate"] {
        let audio = try speechFixture(fixture)
        let original = try await decode(baseline, audio)
        let updated = try await decode(adaptive, audio)
        print("SINGLE", fixture, original, updated)
        if fixture == "print" {
            guard case .final(let before, let oldDelay) = original.last,
                  case .final(let after, let newDelay) = updated.last else {
                Issue.record("Missing final guidance"); continue
            }
            #expect(before == after)
            #expect(newDelay < oldDelay)
            #expect(updated.count == 2)
        } else {
            guard case .final(let before, _) = original.last, case .final(let after, _) = updated.last else {
                Issue.record("Missing command"); continue
            }
            #expect(after == before)
            #expect(updated.count == 2)
            if fixture == "stop" { #expect(updated == original) }
        }
    }
    for (beginning, ending) in [("unfinished", "button"), ("activate", "correction"),
                                ("dictation", "button"), ("print", "correction")] {
        for gap in [100, 200, 280] {
            let audio = try speechFixture(beginning) + [Float](repeating: 0, count: gap * 16) + speechFixture(ending)
            let original = try await decode(baseline, audio)
            let updated = try await decode(adaptive, audio)
            print("GAP", beginning, gap, original, updated)
            let finals = updated.compactMap { event -> String? in
                if case .final(let text, _) = event { return text }
                return nil
            }
            if beginning == "print" {
                #expect(finals.last?.contains("actually") == true)
                #expect(finals.allSatisfy { $0.hasPrefix("show me") })
                if finals.count > 1 { #expect(updated[2] == .began) }
            } else {
                #expect(updated.filter { $0 == .began }.count == 1)
                #expect(finals.count == 1)
                if beginning == "unfinished" { #expect(finals.first?.contains("print button") == true) }
                if beginning == "dictation" { #expect(finals.first?.contains("button") == true) }
                if beginning == "activate" { #expect(finals.first?.contains("undo") == true) }
            }
        }
    }
}

@Test func preserveColdStartNegation() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let recognizer = StreamingRecognizer(adaptive: true)
    try await recognizer.load(directory: root.appendingPathComponent(".build/speech/ParakeetEOU"))
    let file = try AVAudioFile(forReading: root.appendingPathComponent(".build/speech/test-negative.wav"))
    let audio = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: audio)
    let samples = Array(UnsafeBufferPointer(start: audio.floatChannelData![0], count: Int(audio.frameLength)))
        + [Float](repeating: 0, count: 9600)
    for _ in 0..<2 {
        await recognizer.resetSession()
        var finals = [String]()
        for offset in stride(from: 0, to: samples.count, by: 320) {
            for event in try await recognizer.accept(Array(samples[offset..<min(offset + 320, samples.count)])) {
                if case .final(let text, _) = event { finals.append(text) }
            }
        }
        print("NEGATION", finals)
        #expect(finals.count == 1)
        #expect(finals.first?.hasPrefix("don't") == true)
    }
}

@MainActor
@Test func preparedSpeechIsExclusiveAndCancellable() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let preparation = SpeechPreparation(directory: root.appendingPathComponent(".build/speech/ParakeetEOU"))
    preparation.prepare(adaptive: true)
    let cancelled = Task { try await preparation.take(adaptive: true) }
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    let first = try await preparation.take(adaptive: true)
    _ = try await first.accept([Float](repeating: 0.1, count: 960))
    preparation.prepare(adaptive: true)
    preparation.prepare(adaptive: true)
    let second = try await preparation.take(adaptive: true)
    #expect(first !== second)
    let events = try await second.accept([], submit: true)
    #expect(events.isEmpty)
    preparation.prepare(adaptive: false)
    preparation.cancel()
    let fresh = try await preparation.take(adaptive: true)
    #expect(fresh !== second)
}
