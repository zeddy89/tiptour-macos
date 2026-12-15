import AVFoundation
import RealtimeSpeech

/// Use synthetic speech and pixels only. No microphone, display or desktop input.
@main struct LiveSmoke {
    static func main() async throws {
        let args = CommandLine.arguments
        let config = try BasaltConfiguration(server: args[1], model: args[2])
        let recognizer = StreamingRecognizer()
        try await recognizer.load(directory: URL(fileURLWithPath: args[3]))
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[4]))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw VoiceFailure("Cannot allocate audio.") }
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            + [Float](repeating: 0, count: 16000)
        let candidates = ["Open", "Save", "Print", "Export", "Copy", "Close"].enumerated().map { index, label in
            VoiceChoices.Candidate(id: label, label: label, source: "OCR", box: [index * 50, 20, index * 50 + 40, 120])
        }
        for trial in 1...3 {
            var finals = 0
            for offset in stride(from: 0, to: samples.count, by: 320) {
                let chunk = Array(samples[offset..<min(offset + 320, samples.count)])
                for event in try await recognizer.accept(chunk) {
                    guard case let .final(text, silence) = event else { continue }
                    finals += 1
                    let choices = try VoiceChoices(transcript: text, candidates: candidates)
                    let start = ContinuousClock.now
                    let result = try await BasaltDecision.choose(choices, configuration: config,
                        context: BasaltContext(summary: "app=Demo window=Test focus=AXButton cursor(y,x)=100,80"))
                    let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
                    let target = try choices.targetID(for: result)
                    print("Trial", trial, text, result.action, target, "silence ms", silence, "request ms", elapsed)
                    guard target == "Print", result.action == .point else { throw VoiceFailure("Expected point at Print.") }
                }
            }
            guard finals == 1 else { throw VoiceFailure("Expected one turn.") }
        }
        let frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let canvas = CGContext(data: nil, width: 1000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        canvas.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        canvas.fill(frame)
        canvas.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        canvas.fillEllipse(in: CGRect(x: 330, y: 450, width: 100, height: 100))
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fillEllipse(in: CGRect(x: 570, y: 450, width: 100, height: 100))
        let scene = BasaltScene(pid: 1, frame: frame, captured: Date(), detected: Date(), thumbnail: [],
            change: nil, changedAt: nil, focus: "AXWindow", targets: [], image: canvas.makeImage())
        let context = scene.context(app: "Demo", cursor: CGPoint(x: 500, y: 500), previous: nil, includeCrop: true)
        guard context.jpeg != nil else { throw VoiceFailure("Missing synthetic image.") }
        for color in ["red", "blue"] {
            let choices = try VoiceChoices(transcript: "Show me the \(color) icon", candidates: [
                .init(id: "left", label: "Icon", source: "yolo", box: [450,330,550,430]),
                .init(id: "right", label: "Icon", source: "yolo", box: [450,570,550,670])
            ])
            let start = ContinuousClock.now
            let result = try await BasaltDecision.choose(choices, configuration: config, context: context)
            let target = try choices.targetID(for: result)
            print("Crop", color, result.action, target, start.duration(to: .now))
            guard result.action == .point, target == (color == "red" ? "right" : "left") else {
                throw VoiceFailure("Incorrect icon selection.")
            }
        }
    }
}
