#!/bin/bash
# Check both directions so Debug and Release remain interchangeable.
set -euo pipefail
if [[ $# -ne 2 ]]; then
    echo "Usage: $0 previous.app candidate.app" >&2
    exit 2
fi

signing_team() {
    local metadata team
    metadata="$(codesign -dv --verbose=2 "$1" 2>&1)"
    team="$(sed -n 's/^TeamIdentifier=//p' <<< "$metadata")"
    if [[ -z "$team" || "$team" == "not set" ]]; then
        echo "Missing signing team on $1. Check for ad hoc signing." >&2
        return 1
    fi
    printf '%s\n' "$team"
}

requirement() {
    local expression
    expression="$(codesign -d -r- "$1" 2>&1 | sed -n 's/^designated => //p')"
    if [[ -z "$expression" || "$expression" == cdhash* ]]; then
        echo "Missing or build-specific identity on $1." >&2
        return 1
    fi
    printf '%s\n' "$expression"
}

previous_team="$(signing_team "$1")"
candidate_team="$(signing_team "$2")"
if [[ "$previous_team" != "$candidate_team" ]]; then
    echo "Development team changed." >&2
    exit 1
fi

previous_requirement="$(requirement "$1")"
candidate_requirement="$(requirement "$2")"
codesign --verify --deep --strict "$1"
codesign --verify --deep --strict "$2"
codesign --verify -R="$previous_requirement" "$2"
codesign --verify -R="$candidate_requirement" "$1"
echo "Both builds satisfy each other's designated requirement and use the same team."
