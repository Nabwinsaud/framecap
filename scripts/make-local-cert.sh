#!/bin/zsh
# Creates a self-signed "Framecap Local Signing" code-signing certificate in your login keychain.
# build.sh uses it automatically, so macOS remembers Framecap's Screen Recording, Camera and Mic
# permissions across rebuilds (ad-hoc signatures change on every build).
# Not needed if you sign with an Apple Development / Developer ID certificate.
set -euo pipefail
NAME="Framecap Local Signing"

if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "\"$NAME\" already exists."; exit 0
fi

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cfg" <<EOF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cfg" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -out "$TMP/cert.p12" -passout pass:framecap 2>/dev/null
security import "$TMP/cert.p12" -k ~/Library/Keychains/login.keychain-db -P framecap -T /usr/bin/codesign
echo "Created \"$NAME\". Run ./build.sh install."
