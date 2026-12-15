#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d "${TMPDIR:-/tmp}/tiptour-bench.XXXXXX")"
trap 'rm -rf "$dir"' EXIT
swiftc -O -parse-as-library TipTour/Voice/{VoiceProvider,LocalSpeechModel,VoiceDecision,OneJevTunnel,OneJevDecision,BasaltDecision}.swift scripts/DecisionBench.swift -o "$dir/bench"
"$dir/bench" "$@"
