#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tag=${1:?Pass a release tag such as v0.1.0}
[[ $tag =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || { echo "Invalid release tag: $tag" >&2; exit 1; }
version=${tag#v}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
root="$PWD/.build/distribution"
packages="$root/packages"
Scripts/app-signature.sh identity
public_key=$(cat Configuration/sparkle-public-key.txt)
[[ $public_key =~ ^[A-Za-z0-9+/]{43}=$ ]]
xcodebuild -project ImagePreview.xcodeproj -scheme ImagePreview -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$root/Derived" \
    -clonedSourcePackagesDirPath "$packages" -onlyUsePackageVersionsFromResolvedFile \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$version" IMAGE_PREVIEW_UPDATE_KEY="$public_key" build

work=$(mktemp -d "$root/package.XXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/Image Preview.app"
ditto "$root/Derived/Build/Products/Release/Image Preview.app" "$app"
info="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleVersion raw "$info") == "$version" ]]
[[ $(plutil -extract CFBundleShortVersionString raw "$info") == "$version" ]]
[[ $(plutil -extract SUPublicEDKey raw "$info") == "$public_key" ]]
[[ $(plutil -extract SUFeedURL raw "$info") == https://github.com/tomaskubat/image-preview/releases/latest/download/appcast.xml ]]
[[ $(plutil -extract CFBundleIdentifier raw "$info") == local.image-preview ]]
for property in CFBundleName CFBundleDisplayName CFBundleExecutable; do
    [[ $(plutil -extract "$property" raw "$info") == "Image Preview" ]]
done
[[ $(plutil -extract LSMinimumSystemVersion raw "$info") == 26.0 ]]
binary="$app/Contents/MacOS/Image Preview"
[[ $(lipo -archs "$binary") == arm64 ]]
test -d "$app/Contents/Frameworks/Sparkle.framework"
test -n "$(find "$app/Contents/Resources/Samples" -name '*.jpg' -print -quit)"
otool -L "$binary" | awk 'NR>1 {print $1}' > "$work/links"
while IFS= read -r link; do
    case "$link" in
        /usr/lib/*|/System/Library/*) ;;
        @rpath/*) test -e "$app/Contents/Frameworks/${link#@rpath/}" ;;
        *) echo "Nonportable dependency: $link" >&2; exit 1 ;;
    esac
done < "$work/links"
mkdir -p "$app/Contents/Resources/Licenses"
cp "$packages/artifacts/sparkle/Sparkle/LICENSE" "$app/Contents/Resources/Licenses/Sparkle.txt"
cp LICENSE "$app/Contents/Resources/Licenses/Image Preview.txt"
Scripts/app-signature.sh sign "$app"

archive="ImagePreview-$version-arm64.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$work/$archive"
mkdir "$work/unpacked"
ditto -x -k "$work/$archive" "$work/unpacked"
Scripts/app-signature.sh verify "$work/unpacked/Image Preview.app"
mkdir -p "$root/$tag"
mv "$work/$archive" "$root/$tag/$archive"
