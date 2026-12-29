#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/niudive-voice-choice.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/VoiceChoice.swift Tests/Flight/VoiceChoiceChecks.swift -o "$work/check"
"$work/check"
