#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
plist="scripts/Info.plist"
name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$plist")
executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")
icon_file=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$plist")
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

iconset="$staging/AppIcon.iconset"
mkdir "$iconset"
source_icon="assets/WeXcpetGuard-icon.png"
for size in 16 32 128 256 512; do
    /usr/bin/sips -z "$size" "$size" "$source_icon" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    doubled=$((size * 2))
    /usr/bin/sips -z "$doubled" "$doubled" "$source_icon" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$iconset" -o "$app/Contents/Resources/$icon_file"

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
