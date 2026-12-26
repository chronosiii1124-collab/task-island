#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=.build/任务岛.app
codesign --verify --deep --strict "$app"
archs=$(lipo -archs "$app/Contents/MacOS/TaskIsland")
[[ "$archs" == *x86_64* && "$archs" == *arm64* ]]
cmp Resources/Info.plist "$app/Contents/Info.plist"
cmp Resources/phone.html "$app/Contents/Resources/phone.html"
cmp Shared/detection.json "$app/Contents/Resources/detection.json"
