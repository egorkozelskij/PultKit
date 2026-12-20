#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d "$PWD/build/idle.XXXXXXXX")"
trap 'if [[ -n "$pid" ]]; then kill "$pid" 2>/dev/null || true; fi' EXIT
pid=""
mkdir -p "$stage/Sources"
cp -R Sources/ "$stage/Sources/"
# Compile the temporary copy without startup registration, event interception or UI.
# Do not ask for Accessibility/Screen Recording or read the production paths.
python3 - "$stage" <<'PY'
from pathlib import Path
import sys
src=Path(sys.argv[1])/'Sources'
for name in ['Board','PultKit']:
 p=src/(name+'.swift')
 s=p.read_text().replace('FileManager.default.homeDirectoryForCurrentUser','URL(fileURLWithPath: "' + str(src.parent) + '")')
 if name=='PultKit':
  for a,b in [('if firstLaunch {','if firstLaunch && false {'),('if openedDirectly { openSettings() }',''),('let permission = board.system.hasAccess','let permission = false'),('private let trackpad = TrackpadSwipe()','private let trackpad: TrackpadSwipe? = nil'),('statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)','statusItem = NSStatusBar.system.statusItem(withLength: 0);statusItem?.isVisible=false')]:
   assert a in s
   s=s.replace(a,b)
 p.write_text(s)
PY
exe="$stage/PultKitIdle"
xcrun swiftc -O -swift-version 6 -target "$(uname -m)-apple-macos15.0" "$stage"/Sources/*.swift "$stage"/Sources/Modules/*.swift -o "$exe"
"$exe" -hasLaunched YES -thumbnailsEnabled NO -gestureEnabled NO -syncMissionControlOrder NO > "$stage/session.log" 2>&1 &
pid=$!
echo "$stage"
for ((i=0;i<121;i++)); do
    ps -p "$pid" -o pid=,%cpu=,rss=,comm= >> "$stage/idle.log"
    if ((i<120)); then sleep 5; fi
done
awk '{n++; sum+=$2; if(max<$3)max=$3; if(!min||min>$3)min=$3}END{print n,sum/n,min,max}' "$stage/idle.log"
