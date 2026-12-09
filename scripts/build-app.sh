#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
plist="scripts/Info.plist"
name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$plist")
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")
swift build -c release
binary_dir=$(swift build -c release --show-bin-path)
mkdir -p dist
bundle="dist/$name.app"
staging=$(mktemp -d "dist/.bundle.XXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/$name.app"
mkdir -p "$app/Contents/MacOS"
cp "$binary_dir/$executable" "$app/Contents/MacOS/$executable"
cp "$plist" "$app/Contents/Info.plist"
/usr/bin/ditto scripts/Resources "$app/Contents/Resources"

/usr/bin/codesign --force --sign - --timestamp=none "$app"
/usr/bin/codesign --verify --strict "$app"
if [ -d "$bundle" ]; then
    mv "$bundle" "$staging/previous.app"
fi
if ! mv "$app" "$bundle"; then
    if [ -d "$staging/previous.app" ]; then mv "$staging/previous.app" "$bundle"; fi
    exit 1
fi
printf '%s\n' "$(pwd)/$bundle"
