#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
F=$(xcode-select -p)/Library/Developer/Frameworks
L=$(xcode-select -p)/Library/Developer/usr/lib
T="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
[[ -d "$T" ]] && set -- -Xswiftc -plugin-path -Xswiftc "$T" "$@"
export TEMBR_LOG_DIR="${TEMBR_LOG_DIR:-$PWD/.build/test-logs}"
exec swift test -Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
