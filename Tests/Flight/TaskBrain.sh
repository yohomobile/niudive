#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-task.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
{
    sed -n '/^struct MemoSearchFilter {/,/^enum MemoError:/{ /^enum MemoError:/!p; }' iOS/App/NiuMemoClient.swift
    sed '/^enum RouterEars/,$d' Tests/Flight/MemoRouterChecks.swift
    # What a call forgets when the notes are taken back.
    echo '@MainActor final class Forgetful { var noted = true, memory: MemoConversation?, brain: TaskBrain?, board = TaskBoard(), history = [[String: Any]]()'
    sed -n '/^    @discardableResult private func forget()/,/^    }$/p' iOS/App/RouterCall.swift | sed 's/private func/func/'
    echo '}'
} > "$work/Client.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{TaskBrain,SpendGate,ScreenPatch,OwnerAsk,MemoConversation,MemoDigest,MemoDetails,MemoPersonal,MemoVoiceIntent,MemoPrivacy,MemoCard}.swift "$work/Client.swift" Tests/Flight/TaskBrainChecks.swift -o "$work/check"
"$work/check"
