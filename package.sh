#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")" && pwd)"
local_build=false
if [[ "${1:-}" == "--local" ]]; then
    local_build=true
elif [[ $# -ne 0 ]]; then
    printf 'Usage: %s [--local]\n' "$0" >&2
    exit 2
fi
if ! "$local_build"; then
    : "${SPACEBOARD_SIGNING_IDENTITY:?Set a Developer ID Application signing identity}"
    : "${SPACEBOARD_NOTARY_PROFILE:?Set an existing notarytool Keychain profile}"
    if [[ "$SPACEBOARD_SIGNING_IDENTITY" == "-" ]]; then
        printf 'An ad hoc signature cannot be notarized.\n' >&2
        exit 1
    fi
fi

stage="$(mktemp -d "${TMPDIR:-/tmp}/spaceboard-package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
output="$project/dist"
app="$stage/Spaceboard.app"
mkdir -p "$output"
if "$local_build"; then
    arch="${SPACEBOARD_ARCH:-$(uname -m)}"
    SPACEBOARD_ARCH="$arch" SPACEBOARD_SIGNING_IDENTITY=- "$project/build.sh" "$app"
    suffix="$arch-local"
else
    SPACEBOARD_ARCH=universal "$project/build.sh" "$app"
    upload="$stage/notary-upload.zip"
    ditto -c -k --keepParent "$app" "$upload"
    xcrun notarytool submit "$upload" --keychain-profile "$SPACEBOARD_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    suffix=universal
fi
codesign --verify --deep --strict "$app"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
archive="Spaceboard-$version-macos-$suffix.zip"
ditto -c -k --keepParent "$app" "$stage/$archive"
(cd "$stage" && shasum -a 256 "$archive" > "$archive.sha256")
mv -f "$stage/$archive" "$output/$archive"
mv -f "$stage/$archive.sha256" "$output/$archive.sha256"
printf '%s\n' "$output/$archive"
