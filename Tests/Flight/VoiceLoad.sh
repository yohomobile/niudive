#!/bin/bash
# The app's own loading of the voices, with stand-ins for the voices and a folder of its own.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/niudive-voice-load.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library -emit-module -emit-library -static -module-name DiveVoice Tests/Flight/VoiceDouble.swift \
    -emit-module-path "$work/DiveVoice.swiftmodule" -o "$work/libDiveVoice.a"
sed -e 's/UserDefaults\.standard/Phone.store/g; s/URL\.applicationSupportDirectory/Phone.home/; s/private init()/init()/; s/= (quick: 4.0, loading: 1.5)/= (quick: 0.4, loading: 0.15)/' iOS/App/BetterVoice.swift > "$work/BetterVoice.swift"
grep -q 'quick: 0.4' "$work/BetterVoice.swift"
swiftc -swift-version 5 -parse-as-library -I "$work" -L "$work" -lDiveVoice "$work/BetterVoice.swift" iOS/App/VoiceChoice.swift Tests/Flight/VoiceLoadChecks.swift -o "$work/check"
"$work/check" "$work/home"
