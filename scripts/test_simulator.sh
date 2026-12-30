#!/bin/sh
# Not `xcodebuild test`: while the Mac's screen is at the login window, macOS's testmanagerd
# refuses every connection and xcodebuild waits for it forever.
set -eu
cd "$(dirname "$0")/.."
platform=$(xcrun --sdk iphonesimulator --show-sdk-platform-path)
set -- --build-tests --triple arm64-apple-ios27.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)"
swift build "$@"
# simctl lists the oldest iOS version first, and the tests need iOS 27.
device=$(xcrun simctl list devices available | sed -nE 's/^ *iPhone.*\(([0-9A-F-]{36})\).*/\1/p' | tail -1)
# shortcut: --standalone boots no phone, so parallel runs cannot shut down each other's, but gives
# tests no system services; boot the device and drop the flag when a test needs one.
xcrun simctl spawn --standalone "$device" "$platform/Developer/Library/Xcode/Agents/xctest" \
    "$(swift build "$@" --show-bin-path)/healthrTests.xctest"
