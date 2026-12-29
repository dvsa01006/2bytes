#!/bin/bash
# Usage: ./build.sh BUILD_DIRECTORY [FIRMWARE_DIRECTORY [DONGLE_COPY]]
# FIRMWARE_DIRECTORY makes the full build with the files from firmware.sha256 and the dongle unlocked.
# Those files belong to their authors, see README.
# DONGLE_COPY makes it a PRIVATE build for the owner alone, never to be published. It is the full memory of the owner's own dongle, with its serial number.
# Signs ad hoc in a temporary folder: synced folders add attributes that break the signature.
# The disk image keeps the clean copy.
set -euo pipefail
source_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="$(mkdir -p "${1:?Usage: ./build.sh BUILD_DIRECTORY}" && cd "$1" && pwd)"
cd "$source_dir"
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
app="$stage/image/2bytes.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp -X Info.plist "$app/Contents/"
cp -X Resources/AppIcon.icns LICENSE "$app/Contents/Resources/"
cp -RX Resources/ru.lproj "$app/Contents/Resources/"
private="-no-firmware"; owner=()
if [ -n "${2:-}" ]; then
  private=""; [ -z "${3:-}" ] || private="-PRIVATE"
  owner=(-D OWNER) # Opens writing to the dongle.
  mkdir -p "$app/Contents/Resources/Firmware"
  (cd "$2" && shasum -a 256 -c "$source_dir/firmware.sha256" >/dev/null)
  # The maker's pictures of the controllers, beside the firmware folder.
  [ ! -d "$2/../Covers" ] || cp -RX "$2/../Covers" "$app/Contents/Resources/"
  while read -r _ name; do cp -X "$2/$name" "$app/Contents/Resources/Firmware/"; done < firmware.sha256
  if [ -n "${3:-}" ]; then
    # The name ends with the start of the checksum.
    [[ "$(basename "$3" .bin)" == JS_3103_U_DG-*-"$(shasum -a 256 "$3" | cut -c1-8)" ]]
    cp -X "$3" "$app/Contents/Resources/Firmware/"
    chmod 644 "$app/Contents/Resources/Firmware/$(basename "$3")" # The original may be read-only.
  fi
fi
xcrun swiftc -module-cache-path "$stage/cache" -parse-as-library -O ${owner[@]+"${owner[@]}"} -target arm64-apple-macos14.0 Sources/*.swift Sources/Dongle/*.swift -o "$app/Contents/MacOS/2bytes"
xattr -cr "$app"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
ln -s /Applications "$stage/image/Applications"
hdiutil create -quiet -ov -volname "2bytes $version" -srcfolder "$stage/image" -format UDZO "$build_dir/2bytes-$version$private-arm64.dmg"
echo "$build_dir/2bytes-$version$private-arm64.dmg"
