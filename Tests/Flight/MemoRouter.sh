#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-memo-router.XXXXXXXX")
trap 'if test -e "$work/check"; then unlink "$work/check"; fi; unlink "$work/Router.swift"; rmdir "$work"' EXIT
{
    sed -n '/^struct MemoSearchFilter {/,/^enum MemoError:/{ /^enum MemoError:/!p; }' iOS/App/NiuMemoClient.swift
    sed '$d' Tests/Flight/MemoRouterChecks.swift
  sed -n '/^    private func halts(/,/^    }$/p; /^    private func listen(/,/^    }$/p; /^    private func keep(/,/^    }$/p; /^    private static func plain(/p; /^    private func begin(/,/^    }$/p; /^    private func announce(/,/^    }$/p; /^    private func settled(/,/^    }$/p' iOS/App/RouterCall.swift
  echo '}'
  sed -n '/^@MainActor final class Gate {$/,/^}$/p' iOS/App/RouterCall.swift
} > "$work/Router.swift"
swiftc -swift-version 5 -D DEBUG -parse-as-library iOS/App/{CallStage,MemoConversation,MemoDigest,MemoPersonal,MemoVoiceIntent,MemoPrivacy,MemoCard,StopWords,SpendGate,ScreenPatch,OwnerAsk}.swift "$work/Router.swift" -o "$work/check"
"$work/check"
