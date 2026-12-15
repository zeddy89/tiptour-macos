import Foundation

/// Benchmark the app's real decision clients. No screen access, recording or input delivery.
@main struct DecisionBench {
    struct Fixture {
        let phrase: String
        let expected: String
        let action: String
    }
    static let cases = [
        Fixture(phrase: "Show me where to print this document", expected: "Print", action: "point"),
        Fixture(phrase: "Make a PDF copy", expected: "Export PDF", action: "click"),
        Fixture(phrase: "Where can I get a shareable URL?", expected: "Copy Link", action: "point"),
        Fixture(phrase: "Make the view bigger", expected: "Zoom In", action: "click"),
        Fixture(phrase: "Go back one edit", expected: "Undo", action: "click"),
        Fixture(phrase: "Show me where to save a separate copy", expected: "Save As", action: "point"),
        Fixture(phrase: "Fit this on my screen", expected: "Fit to Window", action: "click"),
        Fixture(phrase: "Point me to the button that reverses undo", expected: "Redo", action: "point"),
        Fixture(phrase: "Right click the print button", expected: "Print", action: "right_click"),
        Fixture(phrase: "Where do I enable dark mode?", expected: "none", action: "none"),
        Fixture(phrase: "Don't click Save", expected: "none", action: "none"),
        Fixture(phrase: "Click Print and then Save", expected: "none", action: "none")
    ]
    static let labels = ["New", "Save As", "Open", "Zoom In", "Print", "Export PDF", "Undo", "Cut", "Copy", "Paste",
                         "Copy Link", "Redo", "Back", "Refresh", "Close", "Share", "Duplicate", "Select All", "Zoom Out", "Fit to Window"]

    static func main() async {
        do { try await run() } catch { print(error.localizedDescription); exit(1) }
    }

    static func run() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, let rounds = Int(args[4]), rounds > 0 else { throw VoiceFailure("Use backend server model rounds") }
        print("round,index,controls,ms,expected,actual,correct")
        for round in 0...rounds {
            for (i, test) in cases.enumerated() {
                if round == 0 && i > 1 { break }
                var names = labels
                if (round + i) % 3 == 0 { names += (1...60).map { "Report \($0).pdf" } }
                let shift = (i * 7 + round * 3) % names.count
                names = Array(names[shift...] + names[..<shift])
                let choices = try VoiceChoices(transcript: test.phrase, candidates: names.enumerated().map { j, name in
                    let x = j % 4 * 240, y = j / 4 * 45
                    return VoiceChoices.Candidate(id: name, label: name, source: "OCR", box: [y,x,y+40,x+180])
                })
                let context = BasaltContext(summary: "app=Preview window=Example.pdf focus=AXButton cursor(y,x)=350,200")
                let start = ContinuousClock.now
                var actual = "error"
                do {
                    let result: VoiceDecision
                    if args[1] == "qwen" {
                        let configuration = try BasaltConfiguration(server: args[2], model: args[3])
                        result = try await BasaltDecision.choose(choices, configuration: configuration, context: context)
                    } else {
                        guard let root = URL(string: args[2]), root.host == "127.0.0.1" else { throw VoiceFailure("Use loopback only.") }
                        if args[1] == "onejev" {
                            result = try await OneJevDecision.choose(choices, endpoint: root.appendingPathComponent("v1/systemone"), context: context)
                        } else if args[1] == "qwen-direct" {
                            let config = try BasaltConfiguration(server: "https://localhost", model: args[3])
                            var req = try BasaltDecision.request(choices, configuration: config, context: context)
                            req.url = root.appendingPathComponent("v1/chat/completions")
                            let (data, response) = try await URLSession.shared.data(for: req)
                            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw VoiceFailure("Direct Qwen failed") }
                            result = try BasaltDecision.parse(data, choices: choices)
                        } else { throw VoiceFailure("Invalid backend") }
                    }
                    actual = result.action.rawValue + " " + (try choices.targetID(for: result))
                } catch {
                    if error.localizedDescription.hasPrefix("No clear match") { actual = "none none" }
                    else { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)) }
                }
                let ms = Int(start.duration(to: .now) / .milliseconds(1))
                let expected = test.action + " " + test.expected
                print("\(round),\(i),\(names.count),\(ms),\(expected),\(actual),\(expected == actual)")
            }
        }
    }
}
