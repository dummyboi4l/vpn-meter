#!/bin/bash
# Produce a portable, ad-hoc signed app without the private App Group or WidgetKit extension.
set -euo pipefail
cd "$(dirname "$0")/.."
export METER_BUILD_DIR="${METER_BUILD_DIR:-$PWD/build/public}"
export METER_GROUP=local.meter.preview
destination="${1:-$PWD/dist}"
mkdir -p "$destination"
macos/build.sh
stage=$(mktemp -d "$METER_BUILD_DIR/Package.XXXXXX")
app="$stage/VPN Meter.app"
ditto --norsrc --noextattr "$METER_BUILD_DIR/Derived/Build/Products/Release/VPN Meter.app" "$app"
mv "$app/Contents/PlugIns" "$stage/Unbundled"
strip -S -x "$app/Contents/MacOS/VPNMeter"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$destination/VPN-Meter-macOS-arm64.zip"
mv "$app" "$stage/ArchivedBundle"

