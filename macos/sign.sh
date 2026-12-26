#!/bin/bash
set -eu
cd "$(dirname "$0")"
work="${METER_BUILD_DIR:-$PWD/../build/macOS}"
team=$(security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject -nameopt multiline | sed -nE 's/^ *organizationalUnitName *= ([A-Z0-9]{10})$/\1/p')
identity=$(security find-identity -v -p codesigning | awk '/Apple Development:/ {print $2; exit}')
test -n "$team" && test -n "$identity" || { echo "Apple Development identity required"; exit 1; }
export METER_GROUP="$team.local.soniq.VPNMeter"
./build.sh
app="$work/Derived/Build/Products/Release/VPN Meter.app"
plugin="$app/Contents/PlugIns/MeterWidget.appex"
sign_meter() {
  cat > "$work/$1.entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>com.apple.security.application-groups</key><array><string>$METER_GROUP</string></array>
$3
</dict></plist>
PLIST
  codesign --force --timestamp=none --sign "$identity" --entitlements "$work/$1.entitlements" "$2"
}
sign_meter Widget "$plugin" '<key>com.apple.security.app-sandbox</key><true/>'
sign_meter App "$app" ''
codesign --verify --deep --strict --verbose "$app"
