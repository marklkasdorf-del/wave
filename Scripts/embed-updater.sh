#!/bin/bash
set -euo pipefail
APP="$1"
SLUG="$2"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FRAMEWORK="$ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
test -d "$FRAMEWORK"
mkdir -p "$APP/Contents/Frameworks"
cp -R "$FRAMEWORK" "$APP/Contents/Frameworks/"
install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$APP/Contents/Info.plist")"
python3 - "$APP/Contents/Info.plist" "$ROOT/Scripts/sparkle-public-key.txt" "$SLUG" <<'PY'
import plistlib,sys
from pathlib import Path
p=Path(sys.argv[1]); d=plistlib.loads(p.read_bytes())
d.update(SUFeedURL='https://marklkasdorf-del.github.io/updates/'+sys.argv[3]+'.xml',SUPublicEDKey=Path(sys.argv[2]).read_text().strip(),SUScheduledCheckInterval=86400,SUAllowsAutomaticUpdates=False,SUAutomaticallyUpdate=False,SUVerifyUpdateBeforeExtraction=True,SURequireSignedFeed=True)
# Omit SUEnableAutomaticChecks so Sparkle presents its own opt-in prompt, then checks daily.
p.write_bytes(plistlib.dumps(d))
PY
mkdir -p "$APP/Contents/Resources/LICENSES"
cp "$ROOT/.build/checkouts/Sparkle/LICENSE" "$APP/Contents/Resources/LICENSES/Sparkle.txt"
