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
