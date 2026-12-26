#!/bin/bash
set -eu
cd "$(dirname "$0")"
tmp="$(mktemp -d)"
trap 'rm -f "$tmp/regression"; rmdir "$tmp"' EXIT
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcrun swiftc -swift-version 5 -D TESTING Meter.swift Engine.swift Updates.swift Insights.swift Monitoring.swift Reliability.swift Tabs.swift Panel.swift Sparkline.swift Shared.swift Desktop.swift Tests/Regression.swift -o "$tmp/regression"
"$tmp/regression"
