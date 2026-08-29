#!/bin/bash
#
# Compiles Friday and assembles Friday.app.
#
# There is no Xcode on this machine, so the bundle is put together by hand:
# SwiftPM produces the binary, and this script wraps it in the directory layout
# and Info.plist that macOS expects from an application.
#
# Usage:  Tools/build-app.sh [--release]

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

CONFIG=debug
BUILD_ARGS=()
if [[ "${1:-}" == "--release" ]]; then
    CONFIG=release
    BUILD_ARGS+=(-c release)
fi

APP=build/Friday.app
BOLD=$'\033[1m'; DIM=$'\033[2m'; RESET=$'\033[0m'; GREEN=$'\033[32m'

# Compile through the thermal guard rather than calling swift build directly.
./Tools/cool-build.sh ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"} || exit 1

BINARY=".build/${CONFIG}/Friday"
if [ ! -x "$BINARY" ]; then
    echo "No binary at $BINARY" >&2
    exit 1
fi

printf '\n%sAssembling%s %s\n' "$BOLD" "$RESET" "$APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BINARY" "$APP/Contents/MacOS/Friday"
cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# TCC ties Accessibility and Screen Recording grants to the code signature. A
# stable self-signed identity means those permissions survive a rebuild; ad-hoc
# signing changes the hash every time and macOS would ask again on every build.
IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
           | grep -o '"Friday Local Signing"' | head -1)

if [ -n "$IDENTITY" ]; then
    printf '%ssigning%s with Friday Local Signing\n' "$DIM" "$RESET"
    codesign --force --deep --sign "Friday Local Signing" "$APP" 2>/dev/null
else
    printf '%ssigning%s ad-hoc (run Tools/make-signing-cert.sh for stable permissions)\n' "$DIM" "$RESET"
    codesign --force --deep --sign - "$APP" 2>/dev/null
fi

codesign --verify "$APP" 2>/dev/null \
    && printf '%s✓%s signature valid\n' "$GREEN" "$RESET"

SIZE=$(du -sh "$APP" | cut -f1)
printf '%s✓%s %s built (%s)\n' "$GREEN" "$RESET" "$APP" "$SIZE"
