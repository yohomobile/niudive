#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}"/memo-reader.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -parse-as-library iOS/App/MemoReader.swift Tests/Flight/MemoReaderChecks.swift -o "$work/check"
"$work/check"
