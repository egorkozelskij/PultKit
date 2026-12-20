#!/bin/bash
set -euo pipefail

# Accept the previous names in existing build and signing environments.
PULTKIT_ARCH="${PULTKIT_ARCH-${SPACEBOARD_ARCH:-}}"
PULTKIT_SIGNING_IDENTITY="${PULTKIT_SIGNING_IDENTITY-${SPACEBOARD_SIGNING_IDENTITY:-}}"
PULTKIT_NOTARY_PROFILE="${PULTKIT_NOTARY_PROFILE-${SPACEBOARD_NOTARY_PROFILE:-}}"

project="$(cd "$(dirname "$0")" && pwd)"
local_build=false
format=zip
for option in "$@"; do
    case "$option" in
        --local) local_build=true ;;
        --dmg) format=dmg ;;
        *) printf 'Usage: %s [--local] [--dmg]\n' "$0" >&2; exit 2 ;;
    esac
done

if ! "$local_build"; then
    : "${PULTKIT_SIGNING_IDENTITY:?Set a Developer ID Application signing identity}"
    : "${PULTKIT_NOTARY_PROFILE:?Set an existing notarytool Keychain profile}"
    if [[ "$PULTKIT_SIGNING_IDENTITY" == "-" ]]; then
        printf 'An ad hoc signature cannot be notarized.\n' >&2
        exit 1
    fi
fi

stage="$(mktemp -d "${TMPDIR:-/tmp}/pultkit-package.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
output="$project/dist"
payload="$stage/payload"
app="$payload/PultKit.app"

if "$local_build"; then
    if [[ "$format" == dmg ]]; then
        arch=universal
    else
        arch="${PULTKIT_ARCH:-$(uname -m)}"
    fi
    PULTKIT_ARCH="$arch" PULTKIT_SIGNING_IDENTITY=- "$project/build.sh" "$app"
    suffix="$arch-local"
else
    PULTKIT_ARCH=universal "$project/build.sh" "$app"
    suffix=universal
fi
codesign --verify --deep --strict "$app"

notarize() {
    local upload="$1"
    local staple_target="$2"
    local result="$stage/notary-result.json"
    xcrun notarytool submit "$upload" --keychain-profile "$PULTKIT_NOTARY_PROFILE" \
        --wait --output-format json > "$result"
    if [[ "$(plutil -extract status raw -o - "$result")" != "Accepted" ]]; then
        printf 'Apple did not accept the notarization submission.\n' >&2
        cat "$result" >&2
        return 1
    fi
    xcrun stapler staple "$staple_target"
    xcrun stapler validate "$staple_target"
}

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
archive="PultKit-$version-macos-$suffix.$format"
if [[ "$format" == dmg ]]; then
    ln -s /Applications "$payload/Applications"
    hdiutil create -quiet -srcfolder "$payload" -volname PultKit -format UDZO "$stage/$archive"
    if ! "$local_build"; then
        bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
        codesign --sign "$PULTKIT_SIGNING_IDENTITY" --timestamp --identifier "$bundle_id.dmg" "$stage/$archive"
        notarize "$stage/$archive" "$stage/$archive"
        codesign --verify --strict "$stage/$archive"
    fi
    hdiutil verify "$stage/$archive"
else
    if ! "$local_build"; then
        upload="$stage/notary-upload.zip"
        ditto -c -k --keepParent "$app" "$upload"
        notarize "$upload" "$app"
    fi
    ditto -c -k --keepParent "$app" "$stage/$archive"
fi

(cd "$stage" && shasum -a 256 "$archive" > "$archive.sha256")
mkdir -p "$output"
mv -f "$stage/$archive" "$output/$archive"
mv -f "$stage/$archive.sha256" "$output/$archive.sha256"
printf '%s\n' "$output/$archive"
