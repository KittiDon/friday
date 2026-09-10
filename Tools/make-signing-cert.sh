#!/bin/bash
#
# Creates a stable self-signed code-signing identity for Friday.
#
# Why this exists: macOS ties Accessibility and Screen Recording grants to an
# app's code signature. Ad-hoc signing produces a different hash on every build,
# so macOS forgets those permissions and re-prompts after every rebuild. A
# stable identity means you grant them once.
#
# The certificate is trusted only on this Mac, for code signing only. It is not
# an Apple Developer ID and cannot be used to distribute software.
#
# Usage:  Tools/make-signing-cert.sh

set -uo pipefail

NAME="Friday Local Signing"

# Apple's own LibreSSL, not whatever is first in PATH.
#
# A Homebrew OpenSSL 3 writes PKCS#12 files that Apple's `security import`
# cannot verify — it fails with "MAC verification failed (wrong password?)"
# regardless of the password. LibreSSL ships with macOS and always works, so
# the path is pinned rather than left to PATH order.
OPENSSL=/usr/bin/openssl
[ -x "$OPENSSL" ] || OPENSSL=$(command -v openssl)
# Apple's `security import` cannot verify the MAC on a passwordless PKCS#12 —
# it fails with "MAC verification failed (wrong password?)" regardless of which
# openssl produced the file. The password only protects a temporary file that
# is deleted moments later, so a fixed one is fine.
P12_PASSWORD="friday-local-signing"

BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'
GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RED=$'\033[31m'

fail() {
    printf '%s✗%s %s\n' "$RED" "$RESET" "$1" >&2
    exit 1
}

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$NAME"; then
    printf '%s✓%s "%s" already exists and is valid — nothing to do.\n' "$GREEN" "$RESET" "$NAME"
    exit 0
fi

WORK=$(mktemp -d) || fail "could not create a temporary directory"
trap 'rm -rf "$WORK"' EXIT

printf '%sCreating%s a self-signed code-signing certificate: %s\n\n' "$BOLD" "$RESET" "$NAME"

# extendedKeyUsage=codeSigning is what makes codesign accept the identity;
# without it the certificate imports but is unusable for signing.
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

printf '%s1/4%s generating key and certificate  %s(%s)%s\n' "$DIM" "$RESET" "$DIM" "$($OPENSSL version | cut -d" " -f1-2)" "$RESET"
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -days 3650 -config "$WORK/openssl.cnf" >/dev/null 2>&1 \
    || fail "openssl could not generate the certificate"
[ -s "$WORK/cert.pem" ] || fail "certificate was not written"

printf '%s2/4%s packaging as PKCS#12\n' "$DIM" "$RESET"
"$OPENSSL" pkcs12 -export \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -out "$WORK/identity.p12" -passout "pass:${P12_PASSWORD}" \
    -name "$NAME" >/dev/null 2>&1 \
    || fail "openssl could not package the identity"
[ -s "$WORK/identity.p12" ] || fail "PKCS#12 bundle was not written"

printf '%s3/4%s importing into your login keychain\n' "$DIM" "$RESET"
IMPORT_OUTPUT=$(security import "$WORK/identity.p12" \
    -k ~/Library/Keychains/login.keychain-db \
    -P "$P12_PASSWORD" -T /usr/bin/codesign -A 2>&1)

if ! grep -qi "identity imported\|1 identity" <<<"$IMPORT_OUTPUT"; then
    printf '%s%s%s\n' "$DIM" "$IMPORT_OUTPUT" "$RESET" >&2
    fail "keychain import failed"
fi

printf '%s4/4%s trusting it for code signing\n' "$DIM" "$RESET"
printf '%s    macOS will ask for your password. This is the step that makes the\n' "$YELLOW"
printf '    certificate usable — an untrusted one cannot sign.%s\n' "$RESET"

sudo security add-trusted-cert -d -r trustRoot \
    -p codeSign \
    -k /Library/Keychains/System.keychain "$WORK/cert.pem" \
    || fail "could not add trust settings (was the password entered?)"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$NAME"; then
    printf '\n%s✓%s "%s" is ready.\n' "$GREEN" "$RESET" "$NAME"
    printf '  Tools/build-app.sh will use it automatically from now on.\n'
    printf '  Permissions you grant Friday will survive rebuilds.\n'
else
    fail "certificate was imported and trusted but is still not a valid signing identity"
fi
