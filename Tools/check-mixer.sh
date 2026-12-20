#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/Probe.noindex/PultKit Mixer Check.app"
# Even in a .noindex directory, launching a developer bundle can register it as an app.
unregister_preview() {
    local registry=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    if [[ -x "$registry" && -d "$app" && ! -L "$app" ]]; then
        "$registry" -u "$app" >/dev/null 2>&1 || true
    fi
}
trap unregister_preview EXIT
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
plutil -remove CFBundleURLTypes "$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string local.egor.pultkit-mixer-check "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string 'PultKit Mixer Check' "$app/Contents/Info.plist"
plutil -replace CFBundleName -string 'PultKit Mixer Check' "$app/Contents/Info.plist"
xcrun swiftc -swift-version 6 -O -D MIXER_PROBE Sources/Localization.swift Sources/Modules/Audio.swift Tools/MixerProbe.swift -o "$app/Contents/MacOS/PultKit"
codesign --force --options runtime --sign - "$app"
"$app/Contents/MacOS/PultKit"
