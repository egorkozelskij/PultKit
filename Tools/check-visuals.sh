#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/Local.noindex/PultKit.app"
# Even in a .noindex directory, launching a developer bundle can register it as an app.
unregister_preview() {
    local registry=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    if [[ -x "$registry" && -d "$app" && ! -L "$app" ]]; then
        "$registry" -u "$app" >/dev/null 2>&1 || true
    fi
}
trap unregister_preview EXIT
exe="$app/Contents/MacOS/PultKit"
out="$PWD/build/visuals"
mkdir -p "$out"
for lang in en ru zh-Hans; do
  for theme in dark light; do
    for module in more awake audio system network storage battery displays clipboard files shortcuts automation modules; do
      view="--module=$module"
      if [[ $module == modules ]]; then view=--modules; fi
      dest="$out/$lang-$theme-$module.png"
      "$exe" --render-demo "$dest" "$view" "--$theme" -AppleLanguages "($lang)"
      test -s "$dest"
    done
  done
done
echo 'PASS 78 renders'
