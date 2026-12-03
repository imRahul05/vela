#!/usr/bin/env bash
# Creates a self-signed code-signing certificate named "Vela Local Signing" in your login keychain.
#
# Why: ad-hoc signatures change on every build, so macOS forgets the Microphone, System Audio,
# Calendar and Screen Recording permissions you granted after each update. Signing every build with
# the same certificate keeps Vela's code requirement stable, so grants survive updates.
# scripts/build-app.sh picks this identity up automatically.
#
# Run once per Mac:  ./scripts/create-local-signing-cert.sh
set -euo pipefail

NAME="Vela Local Signing"
KEYCHAIN="${VELA_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
OPENSSL=/usr/bin/openssl

if security find-identity -p codesigning 2>/dev/null | grep -q "\"$NAME\""; then
  echo "A '$NAME' identity already exists in your keychain. Nothing to do."
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
P12_PASS="$("$OPENSSL" rand -hex 16)"

cat > "$WORK/openssl.cnf" <<CONF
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
CONF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "$WORK/openssl.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem"
"$OPENSSL" pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -name "$NAME" -out "$WORK/vela.p12" -passout "pass:$P12_PASS"

# -T lets codesign use the key without a keychain prompt on every build.
security import "$WORK/vela.p12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign

# Trust the certificate for code signing so it shows up in `security find-identity -v`.
# macOS asks for your password (or Touch ID) here.
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

echo
echo "Created '$NAME'. Build with ./scripts/build-app.sh and it will be used automatically."
echo "Grant Vela's permissions once after the first build signed with it; they then persist across updates."
