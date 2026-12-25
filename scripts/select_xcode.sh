#!/bin/bash
# Selects the newest release Xcode on the runner: 27 (iOS 27 SDK, needed for
# iPhone Duo resizing), else the newest 26. Betas and release candidates are
# left out; they also sit behind plain-looking links, so links are followed.
set -euo pipefail
APPS="${1:-/Applications}"
XC=""
for v in 27 26; do
  XC=$(for x in "$APPS"/Xcode_"$v"*.app; do if [ -d "$x" ]; then (cd "$x" && pwd -P); fi; done | { grep -v -i -E "beta|candidate" || true; } | sort -V | tail -1)
  [ -n "$XC" ] && break
done
if [ -z "$XC" ]; then
  echo "::error::No release version of Xcode 26 or 27 on this runner"
  ls -d "$APPS"/Xcode*.app || true
  exit 1
fi
case "$XC" in
  # GitHub keeps one major Xcode per macOS version: 26 on macos-26, 27 on xcode-27.
  *Xcode_26*) echo "::notice::Building with $(basename "$XC") (iOS 26 SDK). For the iOS 27 SDK, run on the xcode-27 runner.";;
esac
if [ "$APPS" = /Applications ]; then sudo xcode-select -s "$XC/Contents/Developer"; xcodebuild -version; else echo "$XC"; fi
