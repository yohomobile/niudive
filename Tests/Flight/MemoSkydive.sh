#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-memo-skydive.XXXXXXXX")
trap 'if test -e "$work/check"; then unlink "$work/check"; fi; rmdir "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/SkydiveInput.swift Tests/Flight/MemoSkydiveChecks.swift -o "$work/check"
"$work/check"
