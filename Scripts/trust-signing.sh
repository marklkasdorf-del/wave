#!/bin/bash
# ONE-TIME, needs a logged-in GUI session (macOS asks for your password): marks the "Wave Dev"
# certificate as trusted for code signing. After this, build.sh signs with the real identity
# (designated requirement = certificate hash) instead of the ad-hoc fallback.
set -euo pipefail
cd "$(dirname "$0")/.."
./Scripts/setup-signing.sh
KC="$PWD/.signing/wave.keychain-db"
security add-trusted-cert -r trustRoot -p codeSign -k "$KC" .signing/cert.pem
security find-identity -v -p codesigning "$KC"
