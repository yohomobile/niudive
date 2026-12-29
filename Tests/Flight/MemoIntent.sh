#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-memo-intent.XXXXXXXX")
trap 'if test -e "$work/check"; then unlink "$work/check"; fi; rmdir "$work"' EXIT
swiftc -swift-version 5 -O -parse-as-library iOS/App/{NiuMemoAccount,NiuMemoClient,MemoVoiceIntent,MemoPrivacy,MemoCard,MemoPersonal,MemoConversation,MemoDigest}.swift Tests/Flight/MemoIntentChecks.swift -o "$work/check"
"$work/check"
