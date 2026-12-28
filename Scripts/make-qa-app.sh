#!/bin/sh
# Build an isolated QA copy of Image Preview with its own bundle identifier.
# The copy keeps its session in a separate defaults domain, so restart scenarios
# can be exercised without touching the session of the real application.
#
# Usage: Scripts/make-qa-app.sh [source.app] [destination.app] [bundle-id]
set -eu

SRC="${1:-.build/local/Build/Products/Release/Image Preview.app}"
DST="${2:-.build/qa/Image Preview QA.app}"
ID="${3:-local.image-preview.qa}"
PLIST="$DST/Contents/Info.plist"

if [ ! -d "$SRC" ]; then
    echo "error: $SRC not found, run 'make build' first" >&2
    exit 1
fi

rm -rf "$DST"
mkdir -p "$(dirname "$DST")"
cp -R "$SRC" "$DST"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleName Image Preview QA" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Image Preview QA" "$PLIST"
# Keep the QA copy out of Finder's Open With list.
/usr/libexec/PlistBuddy -c "Delete :CFBundleDocumentTypes" "$PLIST"
# A copy of a release build must not look for updates.
/usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$PLIST" 2>/dev/null || true
# The changed Info.plist needs a new signature. An ad hoc one keeps the copy independent of the Keychain.
codesign --force --sign - "$DST" >/dev/null 2>&1
codesign --verify --strict "$DST"
echo "QA app ready: $DST ($ID)"
