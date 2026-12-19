#!/bin/bash
# Creates a local self-signed "Review Ninja Development" code-signing certificate
# in your login keychain so debug builds keep a stable code signature across
# rebuilds (preventing repeated macOS Keychain prompts for WebCrypto / login items).
set -euo pipefail

CERT_NAME="Review Ninja Development"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  echo "Certificate \"$CERT_NAME\" is already installed and valid for code signing."
  exit 0
fi

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/review-ninja-dev-cert.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  # An untrusted identity from an earlier canceled run already exists; trust it instead of importing a duplicate.
  security find-certificate -c "$CERT_NAME" -p "$KEYCHAIN" > "$tmp_dir/cert.pem"
else
  cat > "$tmp_dir/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no

[ dn ]
CN = $CERT_NAME

[ v3_codesign ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$tmp_dir/key.pem" \
    -out "$tmp_dir/cert.pem" \
    -days 3650 \
    -config "$tmp_dir/cert.cnf" 2>/dev/null

  # macOS `security import` requires a passworded PKCS#12 bundle (legacy encryption flags for OpenSSL 3 compat).
  pass="review-ninja-local-dev"
  openssl pkcs12 -export \
    -inkey "$tmp_dir/key.pem" \
    -in "$tmp_dir/cert.pem" \
    -out "$tmp_dir/cert.p12" \
    -passout "pass:$pass" \
    -legacy 2>/dev/null || \
  openssl pkcs12 -export \
    -inkey "$tmp_dir/key.pem" \
    -in "$tmp_dir/cert.pem" \
    -out "$tmp_dir/cert.p12" \
    -passout "pass:$pass" 2>/dev/null

  security import "$tmp_dir/cert.p12" \
    -k "$KEYCHAIN" \
    -P "$pass" \
    -T /usr/bin/codesign >/dev/null
fi

echo "Trusting \"$CERT_NAME\" for code signing (approve the macOS prompt)…"
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$tmp_dir/cert.pem"

echo "Done! Verified codesigning identity:"
security find-identity -v -p codesigning "$KEYCHAIN" | grep -F "\"$CERT_NAME\""
