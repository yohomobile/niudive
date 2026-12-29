#!/bin/bash
# Checks the static site. With --legacy it also restores the old desktop update, pinned by its hash.
set -euo pipefail
cd "$(dirname "$0")"
python3 build.py --check
[[ "${1:-}" == --legacy ]] || exit 0
# Preserve the signed feed for people still on the old release.
cd public/updates
read -r sha file < ../../legacy.sha256
test "$file" = Mobile-Dive-1.0-11-Mac-arm64.zip
if [[ ! -s "$file" ]]; then
  tmp=$(mktemp)
  trap 'rm -f "$tmp"' EXIT
  curl -fLsS "https://mobile-dive.web.app/updates/$file" -o "$tmp"
  echo "$sha  $tmp" | shasum -a 256 -c -
  mv "$tmp" "$file"
fi
shasum -a 256 -c ../../legacy.sha256
