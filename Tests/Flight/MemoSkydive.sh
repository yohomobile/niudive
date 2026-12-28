#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-memo-skydive.XXXXXXXX")
trap 'if test -e "$work/check"; then unlink "$work/check"; fi; unlink "$work/Session.swift"; rmdir "$work"' EXIT
{
  sed '$d' Tests/Flight/MemoSkydiveSessionChecks.swift
  sed -n '/^    @discardableResult func beginPrivateMemo(/,/^    \/\/\/ Something its owner wrote/p' iOS/App/PhoneSession.swift | sed '$d'
  echo '}'
} > "$work/Session.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/MemoSkydive.swift Tests/Flight/MemoSkydiveChecks.swift "$work/Session.swift" -o "$work/check"
"$work/check"
