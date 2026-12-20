#!/bin/bash
set -euo pipefail

# Accept the previous names in existing build and signing environments.
PULTKIT_ARCH="${PULTKIT_ARCH-${SPACEBOARD_ARCH:-}}"
PULTKIT_SIGNING_IDENTITY="${PULTKIT_SIGNING_IDENTITY-${SPACEBOARD_SIGNING_IDENTITY:-}}"
PULTKIT_SUPPORT_URL="${PULTKIT_SUPPORT_URL-${SPACEBOARD_SUPPORT_URL:-}}"

project="$(cd "$(dirname "$0")" && pwd)"
destination="${1:-$project/build/Local.noindex/PultKit.app}"
if [[ -x "$destination/Contents/MacOS/PultKit" ]] &&
    pgrep -f "^$destination/Contents/MacOS/PultKit([[:space:]]|$)" >/dev/null; then
    printf 'Quit this copy of PultKit before replacing it.\n' >&2
    exit 1
fi

staging="$(mktemp -d "${TMPDIR:-/tmp}/pultkit-build.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/PultKit.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources" "$(dirname "$destination")"

cp "$project/Info.plist" "$app/Contents/Info.plist"
cp "$project/LICENSE" "$resources/License.txt"
cp "$project/THIRD_PARTY_NOTICES" "$project/Resources/PultStatus.png" "$resources/"
cp -R "$project"/Resources/*.lproj "$resources/"
# Fall back to the same Simplified Chinese catalog for Traditional Chinese preferences.
cp -R "$resources/zh-Hans.lproj" "$resources/zh-Hant.lproj"
if [[ -n "${PULTKIT_SUPPORT_URL:-}" ]]; then
    support_url_pattern='^https://(app\.)?lava\.top/[a-zA-Z0-9._~%/-]+([?][a-zA-Z0-9._~%&=+-]+)?$'
    if [[ ! "$PULTKIT_SUPPORT_URL" =~ $support_url_pattern ]]; then
        printf 'Use the public Lava.top donation URL.\n' >&2
        exit 1
    fi
    plutil -replace PultKitSupportURL -string "$PULTKIT_SUPPORT_URL" "$app/Contents/Info.plist"
fi

iconset="$staging/PultKit.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$project/Assets/pultkit-icon.png" \
        --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$project/Assets/pultkit-icon.png" \
        --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/PultKit.icns"

arch="${PULTKIT_ARCH:-$(uname -m)}"
case "$arch" in arm64|x86_64|universal) ;; *) printf 'Unsupported architecture.\n' >&2; exit 1;; esac
compile() {
    xcrun swiftc -swift-version 6 -O -target "$1-apple-macos15.0" \
        -framework AppKit -framework SwiftUI -framework ApplicationServices -framework ServiceManagement -framework ScreenCaptureKit -framework IOKit \
        "$project"/Sources/*.swift "$project"/Sources/Modules/*.swift -o "$2"
}
if [[ "$arch" == universal ]]; then
    compile arm64 "$staging/arm64"
    compile x86_64 "$staging/x86_64"
    xcrun lipo -create "$staging/arm64" "$staging/x86_64" -output "$app/Contents/MacOS/PultKit"
else
    compile "$arch" "$app/Contents/MacOS/PultKit"
fi

identity="${PULTKIT_SIGNING_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
    codesign --force --sign - --options runtime "$app"
else
    codesign --force --sign "$identity" --timestamp --options runtime "$app"
fi
codesign --verify --deep --strict "$app"

if [[ -e "$destination" ]]; then
    backup="$staging/previous.app"
    mv "$destination" "$backup"
    if ! mv "$app" "$destination"; then
        mv "$backup" "$destination"
        exit 1
    fi
else
    mv "$app" "$destination"
fi
printf '%s\n' "$destination"
