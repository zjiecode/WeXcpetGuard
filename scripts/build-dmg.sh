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
display_name=$(/usr/bin/plutil -extract CFBundleDisplayName raw -o - "$bundle/Contents/Resources/en.lproj/InfoPlist.strings")
icon_file=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$plist")
icon="$bundle/Contents/Resources/$icon_file"
architectures=$(/usr/bin/lipo -archs "$bundle/Contents/MacOS/$executable" | tr ' ' '-')
filename="$name-$version-macos-$architectures.dmg"

staging=$(mktemp -d "$(pwd)/dist/.dmg.XXXXXX")
mount_path="$staging/mounted"
mounted=0
cleanup() {
    if [ "$mounted" -eq 1 ]; then
        /usr/bin/hdiutil detach "$mount_path" >/dev/null || return
    fi
    rm -rf "$staging"
}
trap cleanup EXIT
mkdir "$staging/volume" "$mount_path"
/usr/bin/ditto "$bundle" "$staging/volume/$name.app"
cp "$icon" "$staging/volume/.VolumeIcon.icns"
ln -s /Applications "$staging/volume/Applications"

readwrite_image="$staging/readwrite.dmg"
image="$staging/$filename"
/usr/bin/hdiutil create -srcfolder "$staging/volume" -volname "$display_name" \
    -fs HFS+ -format UDRW "$readwrite_image"
/usr/bin/hdiutil attach -nobrowse -mountpoint "$mount_path" "$readwrite_image"
mounted=1
/usr/bin/xcrun SetFile -a C "$mount_path"
/usr/bin/hdiutil detach "$mount_path"
mounted=0
/usr/bin/hdiutil convert "$readwrite_image" -format UDZO -o "$image"
/usr/bin/swift scripts/set-file-icon.swift "$icon" "$image"
/usr/bin/hdiutil verify "$image"
mv -f "$image" "dist/$filename"
printf '%s\n' "$(pwd)/dist/$filename"
