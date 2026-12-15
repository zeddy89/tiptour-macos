#!/bin/bash
set -euo pipefail
if [[ $# -ne 3 ]]; then
    echo "Usage: $0 /path/to/Build/Products/Release https://server.example.com model-id" >&2
    exit 1
fi
products="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/tiptour-basalt.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
say -v Samantha -o "$test_dir/request.aiff" "Show me where to print this document."
afconvert -f WAVE -d LEI16@16000 -c 1 "$test_dir/request.aiff" "$test_dir/request.wav"
cat > "$test_dir/Smoke.swift" <<'SWIFT'
import Foundation

@main struct BasaltSmokeTest {
    static func main() async {
        do {
            let parameters = CommandLine.arguments
            let configuration = try BasaltConfiguration(server: parameters[1], model: parameters[2])
            let weights = URL(fileURLWithPath: parameters[3])
            try LocalSpeechModel.bundled.verify(at: weights)
            let audio = URL(fileURLWithPath: parameters[4])
            await LocalSpeechEngine.shared.prepare()
            let labels = ["Open", "Save", "Print", "Export", "Copy", "Close"]
            let candidates = labels.enumerated().map { index, label in
                VoiceChoices.Candidate(id: label, label: label, source: "sample",
                    box: [index * 50, 20, index * 50 + 40, 120])
            }
            for attempt in 1...3 {
                let started = ContinuousClock.now
                let transcript = try await LocalSpeechEngine.shared.transcribe(
                    fileURL: audio, modelURL: weights, language: LocalSpeechModel.bundled.languageHint
                )
                let decoded = ContinuousClock.now
                let choices = try VoiceChoices(transcript: transcript, candidates: candidates)
                let decision = try await BasaltDecision.choose(choices, configuration: configuration)
                let target = try choices.targetID(for: decision)
                let completed = ContinuousClock.now
                print("Trial", attempt, transcript, decision.action, target,
                      "ASR", started.duration(to: decoded), "selection", decoded.duration(to: completed))
                guard decision.action == .point, target == "Print" else { throw VoiceFailure("Expected point at Print.") }
            }
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
SWIFT
swiftc -O -parse-as-library -default-isolation MainActor -import-objc-header RustDriver/TipTourDriver.h \
    TipTour/Voice/{VoiceProvider,LocalSpeechModel,LocalSpeech,VoiceDecision,BasaltDecision}.swift "$test_dir/Smoke.swift" \
    -L "$products" -ltiptour_driver -framework Accelerate -framework Metal -framework MetalKit \
    -framework Carbon -lc++ -lz -o "$test_dir/test"
"$test_dir/test" "$2" "$3" "$products/TipTour.app/Contents/Resources/whisper-tiny-Q8_0.gguf" "$test_dir/request.wav"
