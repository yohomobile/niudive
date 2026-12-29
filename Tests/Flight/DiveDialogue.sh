#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/dive-dialogue.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/DiveDialogue.swift Tests/Flight/DiveDialogueChecks.swift -o "$work/check"
"$work/check" "$@"
