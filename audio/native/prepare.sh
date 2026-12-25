#!/usr/bin/env bash
# Fetches the pinned miniaudio.h (0.11.26) into third_party/, which native/audio.c includes. It is in native/ so that
# another pin gives another source key.
set -euo pipefail

COMMIT=877ea4a7c2601c7b0f2a44e83dfac42e6470fea6
SHA256=6b376c7fbb1352ba1e0e432ab66069b335ea9405e45cb6c30b97ef0f3c9c3e0e

cd "$(dirname "$0")/.."
file=third_party/miniaudio.h

sum() {
  if command -v sha256sum > /dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}

[ ! -f "$file" ] || [ "$(sum "$file")" != "$SHA256" ] || exit 0
mkdir -p third_party
# The waits double from one second: some four minutes in all.
curl -fsSL --retry 8 --retry-connrefused -o "$file.part" "https://raw.githubusercontent.com/mackron/miniaudio/$COMMIT/miniaudio.h"
found=$(sum "$file.part")
[ "$found" = "$SHA256" ] || { echo "miniaudio.h has sha256 $found, not $SHA256" >&2; exit 1; }
mv "$file.part" "$file"
