#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/niudive-ears.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
{
    echo 'import Foundation'
    sed -n '/^protocol VoiceInput:/,/^}$/p' iOS/App/PhoneCall.swift
    echo 'final class RouterEars { struct Words: Sendable { let text: String; let final: Bool; let finished: Double } }'
    sed -n '/^protocol CallEars:/,/^}$/p' iOS/App/PhoneEars.swift
} > "$work/Platform.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{LiveVoice,OwnerEars}.swift "$work/Platform.swift" Tests/Flight/OwnerEarsChecks.swift -o "$work/check"
"$work/check"
