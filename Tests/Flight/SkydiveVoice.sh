#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}"/skydive-voice.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
{
    sed -n '/^struct MemoSearchFilter {/,/^enum MemoError:/{ /^enum MemoError:/!p; }' iOS/App/NiuMemoClient.swift
    sed '/^enum PhoneMove/,$d' Tests/Flight/MemoRouterChecks.swift
    sed -n '/^protocol VoiceInput:/,/^}$/p' iOS/App/PhoneCall.swift
    sed -n '/^protocol CallEars:/,/^}$/p' iOS/App/PhoneEars.swift
} > "$work/Platform.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{LiveVoice,SkydiveVoice,DiveAssistant,DiveDialogue,MemoReader,MemoEvidence,MemoVoiceIntent,MemoPrivacy,MemoCard,MemoConversation,MemoPersonal,StopWords}.swift "$work/Platform.swift" Tests/Flight/SkydiveVoiceChecks.swift -o "$work/check"
"$work/check"
