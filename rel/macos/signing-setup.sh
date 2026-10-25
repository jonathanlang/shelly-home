#!/bin/sh
# One-time setup: create a self-signed code signing identity for
# "Shelly Home.app" in a dedicated keychain, outside the project.
#
#   rel/macos/signing-setup.sh
#
# Why: macOS remembers the "Local Network" permission per code signature.
# With ad-hoc signatures every build looks like a new app and asks again;
# with one stable identity the permission survives rebuilds.
#
# The login keychain and trust settings are not touched. The private key and a
# generated keychain password live in $SIGNING_DIR (default below, chmod 700).
# Keep a backup of that directory: a new identity means one more permission
# prompt on every Mac that already uses the app.
set -eu

SIGNING_DIR="${SHELLY_HOME_SIGNING_DIR:-$HOME/Library/Application Support/Shelly Home Build}"
KEYCHAIN="$SIGNING_DIR/signing.keychain-db"
PASSFILE="$SIGNING_DIR/keychain-password"
NAME="Shelly Home (self-signed)"

if [ -f "$KEYCHAIN" ]; then
  echo "identity already set up in $KEYCHAIN"
  security find-identity -p codesigning "$KEYCHAIN"
  exit 0
fi

mkdir -p "$SIGNING_DIR"
chmod 700 "$SIGNING_DIR"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# random keychain/PKCS#12 password, only ever read by build.sh
LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32 >"$PASSFILE"
chmod 600 "$PASSFILE"
PASS="$(cat "$PASSFILE")"

cat >"$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF

# the system's LibreSSL writes a PKCS#12 that `security import` understands
/usr/bin/openssl req -x509 -newkey rsa:3072 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/identity.p12" -passout "pass:$PASS"

# creating a keychain may add it to the user's search list: restore that list
set --
while IFS= read -r keychain; do
  set -- "$@" "$keychain"
done <<LIST
$(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')
LIST
security create-keychain -p "$PASS" "$KEYCHAIN"
security list-keychains -d user -s "$@"
security set-keychain-settings "$KEYCHAIN"   # no auto-lock timeout
security unlock-keychain -p "$PASS" "$KEYCHAIN"
security import "$TMP/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null
# let codesign use the key without a GUI prompt
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KEYCHAIN" >/dev/null

echo "created $NAME in $KEYCHAIN"
security find-identity -p codesigning "$KEYCHAIN"
