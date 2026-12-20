#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
stage="$(mktemp -d "${TMPDIR:-/tmp}/pultkit-check.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
for test in Tests/*.swift; do
    xcrun swiftc -swift-version 6 -D PULTKIT_TEST -target "$(uname -m)-apple-macos15.0" Sources/*.swift Sources/Modules/*.swift "$test" -o "$stage/check"
    "$stage/check"
done
