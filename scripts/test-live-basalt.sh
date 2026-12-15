#!/bin/bash
set -euo pipefail
if [[ $# -ne 3 ]]; then
    echo "Usage: $0 /path/to/Build/Products/Release https://server.example.com model-id" >&2
    exit 1
fi
products="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/tiptour-live.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
say -v Samantha -o "$test_dir/request.aiff" "Show me where to print this document."
afconvert -f WAVE -d LEI16@16000 -c 1 "$test_dir/request.aiff" "$test_dir/request.wav"
sources="$products/../../../SourcePackages/checkouts/FluidAudio/Sources"
ln -s "$products/TipTour.app/Contents/Resources/UIElementDetector.mlmodelc" "$test_dir/UIElementDetector.mlmodelc"
swiftc -profile-generate -O -parse-as-library -I "$sources/MachTaskSelfWrapper/include" -I "$sources/FastClusterWrapper/include" -I "$products" "$products"/{RealtimeSpeech,FluidAudio,FastClusterWrapper,MachTaskSelfWrapper}.o \
    TipTour/Voice/{VoiceProvider,LocalSpeechModel,VoiceDecision,OneJevTunnel,OneJevPrediction,OneJevDecision,BasaltDecision}.swift \
    TipTour/Perception/{NativeElementDetector,LocalPerceptionTargetCache,LocalTargetContinuity,BasaltScene}.swift scripts/LiveSmoke.swift \
    -lc++ -o "$test_dir/test"
LLVM_PROFILE_FILE="$test_dir/test.profraw" "$test_dir/test" "$2" "$3" "$products/TipTour.app/Contents/Resources/ParakeetEOU" "$test_dir/request.wav"
