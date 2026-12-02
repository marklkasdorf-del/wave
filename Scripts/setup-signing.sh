#!/bin/bash
# Creates a stable self-signed code-signing identity ("Wave Dev") in a dedicated keychain at
# .signing/ (gitignored). Signing every build with the same identity keeps the app's designated
# requirement identical, so macOS keeps the Camera/Accessibility permissions across updates.
# Idempotent: does nothing if the identity already exists.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR=".signing"
KC="$PWD/$DIR/wave.keychain-db"
PWFILE="$DIR/keychain-password.txt"
NAME="Wave Dev"

mkdir -p "$DIR"; chmod 700 "$DIR"
if [ -f "$KC" ] && [ -f "$PWFILE" ]; then
  security unlock-keychain -p "$(cat "$PWFILE")" "$KC"
  if security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then exit 0; fi
fi

echo "==> Creating signing identity '$NAME' in $DIR"
rm -f "$KC" "$DIR"/key.pem "$DIR"/cert.pem "$DIR"/wave.p12
PW="$(openssl rand -hex 16)"
umask 077
echo "$PW" > "$PWFILE"
cat > "$DIR/openssl.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$DIR/openssl.cnf" \
  -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$DIR/key.pem" -in "$DIR/cert.pem" -name "$NAME" \
  -out "$DIR/wave.p12" -passout "pass:$PW"
security create-keychain -p "$PW" "$KC"
security set-keychain-settings "$KC"            # never auto-lock
security unlock-keychain -p "$PW" "$KC"
security import "$DIR/wave.p12" -k "$KC" -P "$PW" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$PW" "$KC" >/dev/null
rm -f "$DIR/key.pem" "$DIR/wave.p12" "$DIR/openssl.cnf"
echo "==> Done"
