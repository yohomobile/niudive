#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-tokenqiao.XXXXXXXX")
cp iOS/App/KeyboardLayouts.json "$work/"
trap 'rm -rf "$work"' EXIT
# The real call, with a stand-in for the phone and a server on this Mac.
{
    echo 'import Foundation'
    sed -n '/^protocol VoiceInput:/,/^}$/p; /^@MainActor protocol PhoneCall:/,/^}$/p; /^extension PhoneCall {/,/^}$/p' iOS/App/PhoneCall.swift
    echo 'final class RouterEars { struct Words: Sendable { let text: String; let final: Bool; let finished: Double } }'
    sed -n '/^protocol CallEars:/,/^}$/p' iOS/App/PhoneEars.swift
} > "$work/Call.swift"
swiftc -swift-version 5 -parse-as-library -D DIVE_TOKENQIAO iOS/TokenQiao/{TokenQiao,TokenQiaoLine,TokenQiaoCall,TokenQiaoTalk,TokenQiaoProbe}.swift iOS/App/{ScreenPatch,LiveVoice,Brain,SessionNotices,LaunchName,OwnerWords,Direct,PhoneMove,PhoneSetting,TypingLayout,FlightPolicy,Channel,ScreenFrame,ScreenPose,PilotAction,OwnerAsk,FlightFault,FlightOpening}.swift "$work/Call.swift" Tests/Flight/TokenQiaoChecks.swift -o "$work/check"
python3 Tests/Flight/TokenQiaoGateway.py "$work/check"
