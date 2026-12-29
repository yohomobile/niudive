#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/niudive-digest.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
{
    sed -n '/^struct MemoSearchFilter {/,/^enum MemoError:/{ /^enum MemoError:/!p; }' iOS/App/NiuMemoClient.swift
    sed '/^enum RouterEars/,$d' Tests/Flight/MemoRouterChecks.swift
    sed -n '/^struct PilotInstructions {/,/^}$/p' iOS/App/PhoneSession.swift
} > "$work/Client.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{LaunchName,OwnerWords,Direct,PhoneMove,PhoneSetting,TypingLayout,FlightPolicy,Channel,ScreenFrame,MemoDigest,MemoDetails,MemoConversation,MemoPersonal,MemoVoiceIntent,MemoPrivacy,MemoCard}.swift "$work/Client.swift" Tests/Flight/MemoDigestChecks.swift -o "$work/check"
cp iOS/App/KeyboardLayouts.json "$work/"
"$work/check"
