#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
flags=(--disable-xctest --enable-swift-testing)
# Standalone Command Line Tools ship Swift Testing outside SwiftPM's default framework path.
if [[ -d "$frameworks/Testing.framework" ]]; then
    libs="$(dirname "$frameworks")/usr/lib"
    flags+=(-Xswiftc "-F$frameworks" -Xlinker "-F$frameworks" -Xlinker "-L$libs"
            -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$libs")
fi
exec swift test "${flags[@]}" "$@"
