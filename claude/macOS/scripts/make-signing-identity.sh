#!/bin/bash
# Makes a certificate in your login keychain that signs the app on this Mac only. Run it once.
#
# With it every build has the same identity, so macOS remembers the permissions and keychain access you gave the app.
# To undo: delete the certificate and its private key in Keychain Access.
set -euo pipefail

identity="Mac Internet Files Download Manager Local"
keychain="$(security default-keychain -d user | sed -e 's/^ *"//' -e 's/"$//')"

if security find-identity -v -p codesigning | grep -F "\"$identity\"" >/dev/null; then
  echo "\"$identity\" exists already."
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
password="$(/usr/bin/openssl rand -hex 16)"

cat > "$work/certificate.conf" <<CONF
[req]
distinguished_name = name
x509_extensions = extensions
prompt = no
[name]
CN = $identity
[extensions]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$work/certificate.conf" \
  -keyout "$work/key.pem" -out "$work/certificate.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "$identity" -inkey "$work/key.pem" -in "$work/certificate.pem" \
  -out "$work/identity.p12" -passout "pass:$password"

security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign
echo "macOS now asks for your password, to trust this certificate for signing code."
security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$work/certificate.pem"

echo "Made \"$identity\". The first build asks to use its key: choose Always Allow."
