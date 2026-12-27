#!/bin/bash
# Builds "build/Simple Explorer.app". Needs Xcode or Apple's Command Line Tools.
# With --universal the app runs on Apple and Intel Macs (needs Xcode).
set -euo pipefail
cd "$(dirname "$0")"
flags=(-c release)
if [ "${1:-}" = "--universal" ]; then flags+=(--arch arm64 --arch x86_64); fi
swift build "${flags[@]}"
bin="$(swift build "${flags[@]}" --show-bin-path)"
app="build/Simple Explorer.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/SimpleExplorer" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
codesign --force --sign - "$app"
echo "Built $app"
