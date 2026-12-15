#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
revision=40a23f4c0b333aa17ad8c0f2ea47ec2347f2f355
root="https://huggingface.co/FluidInference/parakeet-realtime-eou-120m-coreml/resolve/$revision/160ms"
cache="$PWD/.build/speech/ParakeetEOU"
mkdir -p "$cache"
while read -r digest relative; do
    path="$cache/$relative"
    if [[ -f "$path" ]] && echo "$digest  $path" | shasum -a 256 --check --status; then continue; fi
    mkdir -p "$(dirname "$path")"
    temporary="$(mktemp "$path.XXXXXX")"
    trap 'rm -f "$temporary"' EXIT
    curl -fsSL --retry 3 "$root/$relative" -o "$temporary"
    echo "$digest  $temporary" | shasum -a 256 --check
    mv "$temporary" "$path"
    trap - EXIT
done < scripts/parakeet-eou.sha256
if [[ -n "${TARGET_BUILD_DIR:-}" && -n "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]]; then
    destination="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/ParakeetEOU"
    while read -r digest relative; do
        mkdir -p "$destination/$(dirname "$relative")"
        install -m 644 "$cache/$relative" "$destination/$relative"
    done < scripts/parakeet-eou.sha256
fi
