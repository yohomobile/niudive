#!/bin/bash
# The app's own reading of replies, with stand-ins for the iPhone's audio.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/niudive-spoken.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
grep -v '^import AVFAudio' iOS/App/SpokenReply.swift > "$work/SpokenReply.swift"
{
    echo 'import Foundation'
    echo 'enum Pieces {'
    sed -n '/^    struct Run: /p; /^    static func written(/,/^    }$/p; /^    static func runs(in/,/^    }$/p; /^    public static func pieces(of/,/^    }$/p' iOS/Voice/Sources/DiveVoice/MandarinVoice.swift
    echo '}'
} > "$work/Pieces.swift"
swiftc -swift-version 5 -parse-as-library "$work"/{SpokenReply,Pieces}.swift Tests/Flight/{SpokenDouble,SpokenChecks}.swift -o "$work/check"
"$work/check"
