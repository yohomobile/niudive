#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-memo-privacy.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/{NiuMemoAccount,NiuMemoClient,MemoDigest,MemoVoiceIntent,MemoPrivacy,MemoCard}.swift Tests/Flight/MemoPrivacyChecks.swift -o "$work/check"
"$work/check"
