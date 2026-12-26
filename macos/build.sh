#!/bin/bash
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
work="${METER_BUILD_DIR:-$PWD/../build/macOS}"
mkdir -p "$work/Source"
cp *.swift *.icns *.png *.plist project.yml "$work/Source/"
cp -R Widget "$work/Source/"
cd "$work/Source"
xcodegen generate
xcodebuild -quiet -scheme VPNMeter -configuration Release -derivedDataPath "$work/Derived" -destination 'platform=macOS,arch=arm64' METER_GROUP="${METER_GROUP:-local.meter.preview}" build
