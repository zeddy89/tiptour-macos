import AppKit
import AVFoundation
import RealtimeSpeech

/// Use synthetic speech and pixels only. No microphone, display or desktop input.
#if !PREDICTION_BENCH
@main
#endif
struct LiveSmoke {
    @MainActor static func main() async {
        do { try await run() } catch { print(error.localizedDescription); exit(1) }
    }

    @MainActor static func grid() -> CGImage {
        let surface = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 1000,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: surface)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1600, height: 1000).fill()
        let names = ["New", "Save As", "Open", "Zoom In", "Print", "Export PDF", "Undo", "Cut", "Copy", "Paste",
                     "Copy Link", "Redo", "Back", "Refresh", "Close", "Share", "Duplicate", "Select All", "Zoom Out", "Fit to Window"]
        for (i, name) in names.enumerated() {
            let x = CGFloat(40 + 390 * (i % 4)), y = CGFloat(60 + 190 * (i / 4))
            NSColor(white: 0.90, alpha: 1).setFill()
            NSBezierPath(roundedRect: CGRect(x: x, y: y, width: 330, height: 85), xRadius: 12, yRadius: 12).fill()
            (name as NSString).draw(at: CGPoint(x: x + 25, y: y + 23),
                                    withAttributes: [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return surface.cgImage!
    }

    static func detect(_ image: CGImage) async throws -> [LocalPerceptionTargetCache.SnapshotTarget] {
        let detector = NativeElementDetector.shared
        guard detector.isAvailable else { throw VoiceFailure("Missing bundled UI detector.") }
        _ = await detector.detectElements(in: image)
        let local = LocalPerceptionTargetCache()
        let size = CGSize(width: image.width, height: image.height)
        local.update(elements: detector.getCachedElements().elements, imageSize: size,
                     displayFrame: CGRect(origin: .zero, size: size))
        return local.currentTargets()
    }

    @MainActor static func run() async throws {
        let args = CommandLine.arguments
        let tunnel = OneJevTunnel()
        defer { tunnel.stop() }
        let useOneJev = args[2] == OneJevDecision.model
        func choose(_ choices: VoiceChoices, context: BasaltContext) async throws -> VoiceDecision {
            if useOneJev {
                let url = try await tunnel.endpoint(for: args[1])
                return try await OneJevDecision.choose(choices, endpoint: url, context: context)
            }
            let config = try BasaltConfiguration(server: args[1], model: args[2])
            return try await BasaltDecision.choose(choices, configuration: config, context: context)
        }
        if useOneJev {
            let endpoint = try await tunnel.endpoint(for: args[1])
            print("OneJev setup test ms", try await OneJevDecision.check(endpoint: endpoint))
        }
        let recognizer = StreamingRecognizer()
        try await recognizer.load(directory: URL(fileURLWithPath: args[3]))
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: args[4]))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw VoiceFailure("Cannot allocate audio.") }
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            + [Float](repeating: 0, count: 16000)
        let image = grid()
        let initial = try await detect(image)
        let candidates = initial.map { VoiceChoices.Candidate(id: $0.id, label: $0.label, source: $0.source, box: $0.normalizedBox2D) }
        for trial in 1...5 {
            let origin = ContinuousClock.now
            var finals = 0
            for offset in stride(from: 0, to: samples.count, by: 320) {
                let arrival = origin.advanced(by: .milliseconds((offset + 320) / 16))
                try await Task.sleep(until: arrival, clock: .continuous)
                let chunk = Array(samples[offset..<min(offset + 320, samples.count)])
                for event in try await recognizer.accept(chunk) {
                    guard case let .final(text, silence) = event else { continue }
                    finals += 1
                    let choices = try VoiceChoices(transcript: text, candidates: candidates)
                    let start = ContinuousClock.now
                    let result = try await choose(choices,
                        context: BasaltContext(summary: "app=Demo window=Test focus=AXButton cursor(y,x)=100,80"))
                    let elapsed = Int(start.duration(to: .now) / .milliseconds(1))
                    let target = try choices.targetID(for: result)
                    guard result.action == .point, let prior = initial.first(where: { $0.id == target }),
                          prior.label.lowercased() == "print" else { throw VoiceFailure("Expected point at Print.") }
                    let recheck = ContinuousClock.now
                    let updated = try await detect(image)
                    guard updated.contains(where: {
                        LocalTargetContinuity.matches(label: $0.label, source: $0.source, box: $0.globalBox, display: $0.displayFrame,
                            previousLabel: prior.label, previousSource: prior.source, previousBox: prior.globalBox, previousDisplay: prior.displayFrame)
                    }) else { throw VoiceFailure("Lost the Print target during verification.") }
                    let end = ContinuousClock.now
                    let verified = Int(recheck.duration(to: end) / .milliseconds(1))
                    let total = silence + Int(arrival.duration(to: end) / .milliseconds(1))
                    print("Trial", trial, text, result.action, prior.label, "controls", initial.count,
                          "pause", silence, "request", elapsed, "verification", verified, "to verified target ms", total)
                }
            }
            guard finals == 1 else { throw VoiceFailure("Expected one turn.") }
        }
        if useOneJev { return } // Crops always go to the configured Basalt model.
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
            let result = try await choose(choices, context: context)
            let target = try choices.targetID(for: result)
            print("Crop", color, result.action, target, start.duration(to: .now))
            guard result.action == .point, target == (color == "red" ? "right" : "left") else {
                throw VoiceFailure("Incorrect icon selection.")
            }
        }
    }
}
