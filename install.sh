#!/bin/bash
# Builds Wave and installs it to /Applications. Asks two optional questions (Return = default).
set -euo pipefail
cd "$(dirname "$0")"
BUNDLE_ID="com.marklkasdorf.wave"

read -r -p "Panic website for the open-palm pose [https://www.google.com]: " PANIC
PANIC="${PANIC:-https://www.google.com}"
read -r -p "Which hand do you wave with? (right/left) [right]: " HAND
case "$(echo "${HAND:-right}" | tr '[:upper:]' '[:lower:]')" in
  l|left) HAND=left ;;
  *) HAND=right ;;
esac

./build.sh

osascript -e 'tell application "Wave" to quit' >/dev/null 2>&1 || true
sleep 1
rm -rf /Applications/Wave.app
cp -R dist/Wave.app /Applications/Wave.app

# Only seed the panic site on a fresh choice; the app applies it once on next launch.
defaults write "$BUNDLE_ID" panicURL -string "$PANIC"
defaults write "$BUNDLE_ID" dominantHand -string "$HAND"

echo "Installed /Applications/Wave.app (panic site: $PANIC, hand: $HAND)."
open /Applications/Wave.app
