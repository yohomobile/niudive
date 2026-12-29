#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-stop.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/StopWords.swift Tests/Flight/StopChecks.swift -o "$work/check"
"$work/check"
