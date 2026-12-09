#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' scripts/Info.plist)
bundle="dist/$name.app"
if [ ! -d "$bundle" ]; then
    printf 'Run ./scripts/build-app.sh to build %s.app first.\n' "$name" >&2
    exit 1
fi

/usr/bin/codesign --verify --strict "$bundle"
plist="$bundle/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")
display_name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleDisplayName' "$plist")
architectures=$(/usr/bin/lipo -archs "$bundle/Contents/MacOS/$executable" | tr ' ' '-')
filename="$name-$version-macos-$architectures.dmg"

staging=$(mktemp -d 'dist/.dmg.XXXXXX')
trap 'rm -rf "$staging"' EXIT
mkdir "$staging/volume"
/usr/bin/ditto "$bundle" "$staging/volume/$name.app"
ln -s /Applications "$staging/volume/Applications"

image="$staging/$filename"
/usr/bin/hdiutil create -srcfolder "$staging/volume" -volname "$display_name" \
    -fs HFS+ -format UDZO "$image"
/usr/bin/hdiutil verify "$image"
mv -f "$image" "dist/$filename"
printf '%s\n' "$(pwd)/dist/$filename"
