#!/bin/bash
# Copyright (C) 2026 LWQ
# SPDX-License-Identifier: GPL-3.0-only
# 任务岛 · 本地预览测试构建 · LWQ
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/cache
cache="$PWD/.build/cache"
app="$PWD/.build/任务岛.app"
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$cache" Sources/Artwork.swift Resources/Icon.swift -o .build/icon
.build/icon "$PWD/.build"
build_arch() {
    local arch="$1"
    echo "Building $arch"
    swiftc -swift-version 5 -target "$arch-apple-macosx14.0" -module-cache-path "$cache" -O -whole-module-optimization -file-prefix-map "$PWD"=. Sources/*.swift -o ".build/TaskIsland-$arch" -lsqlite3
}
build_arch arm64 &
arm=$!
build_arch x86_64
wait "$arm"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create .build/TaskIsland-{arm64,x86_64} -output "$app/Contents/MacOS/TaskIsland"
cp Resources/Info.plist "$app/Contents/"
cp .build/TaskPet.icns "$app/Contents/Resources/TaskIsland.icns"
cp LICENSE Resources/BarkStore.png Shared/detection.json 使用说明.txt "$app/Contents/Resources/"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
lipo -archs "$app/Contents/MacOS/TaskIsland"
