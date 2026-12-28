#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-spend.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/{OwnerAsk,SpendGate,ScreenPatch}.swift Tests/Flight/SpendChecks.swift -o "$work/check"
"$work/check"
