#!/bin/bash
# Create a self-signed "ReadAloud Local Dev" code-signing identity in its own keychain file
# (~/.readaloud-signing/dev.keychain-db). The login keychain is not touched and the keychain is not
# added to the search list. build-app.sh uses it when the login keychain is locked (over SSH), so
# dev builds keep the same signature and macOS keeps the Accessibility permission across rebuilds.
# Local development only: the certificate is not trusted by other Macs. Never commit it.
set -euo pipefail
D=$HOME/.readaloud-signing
KC=$D/dev.keychain-db
if [[ -f $KC ]]; then echo "already exists: $KC"; exit 0; fi
mkdir -p "$D"
chmod 700 "$D"
cd "$D"
cat > cert.cnf <<EOF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=ReadAloud Local Dev
[ext]
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
basicConstraints=critical,CA:false
EOF
openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 3650 -config cert.cnf 2>/dev/null
openssl pkcs12 -export -legacy -inkey key.pem -in cert.pem -out id.p12 -passout pass:readaloud 2>/dev/null \
  || openssl pkcs12 -export -inkey key.pem -in cert.pem -out id.p12 -passout pass:readaloud
security create-keychain -p readaloud "$KC"
security unlock-keychain -p readaloud "$KC"
security import id.p12 -k "$KC" -P readaloud -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k readaloud "$KC" >/dev/null 2>&1
rm -f key.pem id.p12
echo "created $KC"
