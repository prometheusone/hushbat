#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Builds "Hushbat Open.app" from this checkout into build/. Needs Xcode on an Apple silicon Mac.
#
#   App/build.sh            build and sign for this Mac only
#   App/build.sh --open     build, then open the app
#
# The app is signed ad hoc unless HUSHBAT_OPEN_SIGNING_IDENTITY names a certificate in your keychain.
# macOS ties the Accessibility permission to the signature, so with ad hoc signing you allow the app
# again after every rebuild. A certificate of your own (a free Apple Development one is enough) keeps it.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
OPEN=0
case "${1:-}" in
    "") ;;
    --open) OPEN=1 ;;
    *) printf 'Usage: %s [--open]\n' "$0" >&2; exit 2 ;;
esac
IDENTITY="${HUSHBAT_OPEN_SIGNING_IDENTITY:--}"
OUTPUT="$ROOT/build"
PRODUCTS="$ROOT/.build/xcode/Build/Products/Release"
mkdir -p "$OUTPUT"

for scheme in HushbatOpen LocalFlowClipboard; do
    printf 'Building %s\n' "$scheme"
    xcodebuild build -scheme "$scheme" -configuration Release \
        -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$ROOT/.build/xcode" \
        -clonedSourcePackagesDirPath "$ROOT/.build" \
        -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO \
        > "$OUTPUT/$scheme-build.log" 2>&1 || {
            tail -n 60 "$OUTPUT/$scheme-build.log"
            printf 'The full log is in %s\n' "$OUTPUT/$scheme-build.log" >&2
            exit 1
        }
done

WORK="$(mktemp -d "$OUTPUT/assemble.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Hushbat Open.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$PRODUCTS/HushbatOpen" "$APP/Contents/MacOS/HushbatOpen"
cp App/Info.plist "$APP/Contents/Info.plist"
# The paste reads the clipboard through this helper; without it nothing is pasted.
cp "$PRODUCTS/LocalFlowClipboard" "$APP/Contents/Helpers/LocalFlowClipboard"
# The model manifest lives in the Kit's resource bundle.
cp -R "$PRODUCTS/hushbat_HushbatDictationKit.bundle" "$APP/Contents/Resources/"
xcrun swift App/icon.swift "$WORK/HushbatOpen.iconset"
iconutil -c icns -o "$APP/Contents/Resources/HushbatOpen.icns" "$WORK/HushbatOpen.iconset"
for licence in LICENSE NOTICE THIRD-PARTY.md; do cp "$licence" "$APP/Contents/Resources/"; done
cp App/LICENSE "$APP/Contents/Resources/LICENSE-APP"

codesign --force --sign "$IDENTITY" "$APP/Contents/Helpers/LocalFlowClipboard"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"

TARGET="$OUTPUT/Hushbat Open.app"
if [ -e "$TARGET" ]; then mv "$TARGET" "$WORK/previous.app"; fi
mv "$APP" "$TARGET"
printf 'Built %s\n' "$TARGET"
if [ "$IDENTITY" = "-" ]; then
    printf 'Signed for this Mac only. After a rebuild, remove and add it again under Privacy & Security, Accessibility.\n'
fi
if [ "$OPEN" = 1 ]; then open "$TARGET"; fi
