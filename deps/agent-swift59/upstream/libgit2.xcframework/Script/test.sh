#!/bin/bash

# Build the package for every platform it claims to support.
# Usage: ./test.sh

cd "$(dirname "$0")/.."

SCHEME="GitKit"

test_build() {
    DESTINATION=$1
    echo "[*] test build for $DESTINATION"
    xcodebuild -scheme $SCHEME -destination "$DESTINATION" | xcbeautify
    EXIT_CODE=${PIPESTATUS[0]}
    echo "[*] finished with exit code $EXIT_CODE"
    if [ "$EXIT_CODE" -ne 0 ]; then
        echo "[!] failed to build for $DESTINATION"
        exit 1
    fi
}

test_build "generic/platform=macOS"
test_build "generic/platform=iOS"
test_build "generic/platform=iOS Simulator"

echo "[*] running unit tests on macOS (these clone from github.com)"
swift test || exit 1

echo "[*] done $(basename "$0")"
