#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/speech
scripts/bundle-parakeet.sh
generate_sample() {
    local base=".build/speech/test-$1"
    say -v Samantha -o "$base.aiff" "$2"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$base.aiff" "$base.wav"
}
generate_sample print "Show me where to print this document."
generate_sample scroll "Scroll down."
generate_sample stop "Stop listening."
generate_sample negative "Don't click save."
generate_sample unfinished "Where is the"
generate_sample button "Print button."
generate_sample activate "Click the print button."
generate_sample correction "Actually, undo."
generate_sample dictation "Type the words"
swift test -c release --package-path RealtimeSpeech
