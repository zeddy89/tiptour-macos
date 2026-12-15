#!/bin/bash
set -euo pipefail
if [[ $# -ne 4 || ! "${TIPTOUR_COMPARISON:-prediction}" =~ ^(prediction|endpoint)$ ]]; then
    echo "Usage: $0 /path/to/Build/Products/Release ssh-alias output.csv rounds" >&2
    exit 1
fi
out="$(cd "$(dirname "$3")" && pwd)/$(basename "$3")"
if [[ -e "$out" || -L "$out" || ! "$4" =~ ^[1-9][0-9]*$ ]]; then
    echo "Specify a new CSV path and a positive integer round count." >&2
    exit 1
fi
products="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/tiptour-live.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
cat > "$test_dir/cases" <<'CASES'
Print|Show me where to print this document.
Undo|Show me where to undo.
Zoom In|Make the view bigger.
Export PDF|Make a PDF copy.
Copy Link|Where is copy link?
Save As|Show me the Save As button.
Redo|Where is redo?
Print|Where is print?
Zoom Out|Make the view smaller.
Close|Where is the close button?
Save As|Show me print, no, save as.
Undo|Click the print button, actually undo.
none|Where is dark mode?
none|Don't click save.
CASES
i=0
while IFS='|' read -r expected phrase; do
    i=$((i+1))
    say -v Samantha -o "$test_dir/$i.aiff" "$phrase"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$test_dir/$i.aiff" "$test_dir/$i.wav"
done < "$test_dir/cases"
sources="$products/../../../SourcePackages/checkouts/FluidAudio/Sources"
ln -s "$products/TipTour.app/Contents/Resources/UIElementDetector.mlmodelc" "$test_dir/UIElementDetector.mlmodelc"
swiftc -D PREDICTION_BENCH -profile-generate -O -parse-as-library -I "$sources/MachTaskSelfWrapper/include" -I "$sources/FastClusterWrapper/include" -I "$products" "$products"/{RealtimeSpeech,FluidAudio,FastClusterWrapper,MachTaskSelfWrapper}.o \
    TipTour/Voice/{VoiceProvider,LocalSpeechModel,VoiceDecision,OneJevTunnel,OneJevPrediction,OneJevDecision,BasaltDecision}.swift \
    TipTour/Perception/{NativeElementDetector,LocalPerceptionTargetCache,LocalTargetContinuity,BasaltScene}.swift scripts/LiveSmoke.swift scripts/PredictionBench.swift \
    -lc++ -o "$test_dir/test"
LLVM_PROFILE_FILE="$test_dir/test.profraw" "$test_dir/test" "$2" "$products/TipTour.app/Contents/Resources/ParakeetEOU" "$test_dir" "$out" "$4" "${TIPTOUR_COMPARISON:-prediction}"
