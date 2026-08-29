#!/bin/bash
#
# Creates a stable self-signed code-signing identity for Friday.
#
# Why this exists: macOS ties Accessibility and Screen Recording grants to an
# app's code signature. Ad-hoc signing produces a different hash on every build,
# so macOS would forget the permissions and re-prompt after every rebuild. A
# stable identity means you grant them once.
#
# This creates a certificate that is trusted only on this Mac, for signing only.
# It is not an Apple Developer ID and cannot be used to distribute software.
#
# Usage:  Tools/make-signing-cert.sh

set -euo pipefail

NAME="Friday Local Signing"
BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'
GREEN=$'\033[32m'; YELLOW=$'\033[33m'

if security find-identity -v -p codesigning | grep -q "$NAME"; then
    printf '%s✓%s "%s" already exists — nothing to do.\n' "$GREEN" "$RESET" "$NAME"
    exit 0
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

printf '%sCreating%s a self-signed code-signing certificate: %s\n\n' "$BOLD" "$RESET" "$NAME"

# extendedKeyUsage=codeSigning is what makes codesign accept the identity;
# without it the certificate exists but is not usable for signing.
cat > "$WORK/openssl.cnf" <<'CONF'
[ req ]
distinguished_name = dn
x509_extensions    = ext
prompt             = no

[ dn ]
CN = Friday Local Signing

[ ext ]
basicConstraints       = critical,CA:false
keyUsage               = critical,digitalSignature
extendedKeyUsage       = critical,codeSigning
subjectKeyIdentifier   = hash
CONF

openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -days 3650 -config "$WORK/openssl.cnf" 2>/dev/null

openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -out "$WORK/identity.p12" -passout pass: -name "$NAME" 2>/dev/null

printf '%sImporting into your login keychain...%s\n' "$DIM" "$RESET"
security import "$WORK/identity.p12" \
    -k ~/Library/Keychains/login.keychain-db \
    -P "" -T /usr/bin/codesign -A >/dev/null

printf '%sTrusting it for code signing — macOS will ask for your password.%s\n' "$YELLOW" "$RESET"
sudo security add-trusted-cert -d -r trustRoot \
    -p codeSign \
    -k /Library/Keychains/System.keychain "$WORK/cert.pem"

if security find-identity -v -p codesigning | grep -q "$NAME"; then
    printf '\n%s✓%s "%s" is ready.\n' "$GREEN" "$RESET" "$NAME"
    printf '  Tools/build-app.sh will now use it automatically.\n'
    printf '  Permissions you grant Friday will survive rebuilds.\n'
else
    printf '\n%s!%s Certificate imported but not showing as a signing identity.\n' "$YELLOW" "$RESET"
    printf '  Builds will fall back to ad-hoc signing, which still works.\n'
    exit 1
fi
