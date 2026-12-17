#!/bin/bash
# swift test, also on Macs that only have the Command Line Tools. Those ship
# Swift Testing outside the default search path, and don't ship XCTest at all.
set -euo pipefail
cd "$(dirname "$0")/.."
DEV=$(xcode-select -p)
FLAGS=()
if [ "$DEV" = /Library/Developer/CommandLineTools ]; then
  F="$DEV/Library/Developer/Frameworks"
  FLAGS=(-Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F"
         -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$DEV/Library/Developer/usr/lib")
fi
exec swift test ${FLAGS[@]+"${FLAGS[@]}"} "$@"
