#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/Local.noindex/PultKit.app"
bin="$app/Contents/MacOS/PultKit"
resources="$app/Contents/Resources"
codesign --verify --deep --strict "$app"
archs="$(xcrun lipo -archs "$bin")"
[[ "$archs" == *arm64* && "$archs" == *x86_64* ]]

for arch in arm64 x86_64; do
    xcrun vtool -arch "$arch" -show-build "$bin" | grep -E 'minos 15\.0$'
done
cmp LICENSE "$resources/License.txt"
cmp THIRD_PARTY_NOTICES "$resources/THIRD_PARTY_NOTICES"
cmp Resources/PultStatus.png "$resources/PultStatus.png"
plutil -lint "$app/Contents/Info.plist" "$resources"/*.lproj/*.strings
python3 - "$app" <<'PY'
from pathlib import Path
import json, plistlib, subprocess, re, sys
bundle = Path(sys.argv[1]) / 'Contents'
info = plistlib.loads((bundle / 'Info.plist').read_bytes())
assert info['CFBundleIdentifier'] == 'local.egor.spaceboard'
assert set(info['CFBundleURLTypes'][0]['CFBundleURLSchemes']) == {'spaceboard','pultkit'}
assert info['LSMinimumSystemVersion'] == '15.0'
for lang in ['en','ru','zh-Hans','zh-Hant']:
    folder = bundle / 'Resources' / (lang + '.lproj')
    data = json.loads(subprocess.check_output(['plutil','-convert','json','-o','-',str(folder/'Localizable.strings')]))
    if lang == 'en':
        keys = set(data)
    assert keys == set(data), (lang,keys.symmetric_difference(data))
    for k,v in data.items():
        assert sorted(re.findall(r'%(?:lld|@|d|%)', k)) == sorted(re.findall(r'%(?:lld|@|d|%)',v)),(lang,k)
print('Verified localized keys per language',len(keys))
PY
