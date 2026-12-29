#!/bin/bash
# Exercise the app's detector with Swift Foundation on a non-Chinese phone.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/niudive-chinese-replies.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
{
  echo 'import Foundation'
  echo 'import NaturalLanguage'
  echo 'enum Check {'
  sed -n '/^    private static func language(of text:/,/^    }$/p' iOS/App/SpokenReply.swift
  cat <<'SWIFT'
    static func run() {
        for words in ["中文回复。", "上次一共418美元。", "咖啡、茶", "準備好了。", "NiuMemo 已连接。", "请确认"] {
            precondition(language(of: words, preferredLanguage: "en-US") == "zh", words)
        }
        // A name in an English sentence stays in it, and a Japanese phone reads kanji its own way.
        precondition(language(of: "I sent it to 王伟 just now.", preferredLanguage: "zh-CN") == "en")
        precondition(language(of: "東京駅", preferredLanguage: "ja-JP") == "ja")
        for words in ["OK", "。", "東京です。", "東京カフェ。"] {
            precondition(language(of: words, preferredLanguage: "en-US") != "zh", words)
        }
    }
}
Check.run()
print("PASS Chinese voice detection with Chinese punctuation, mixed English, short prices and Japanese kana")
SWIFT
} > "$work/Check.swift"
swift "$work/Check.swift"
