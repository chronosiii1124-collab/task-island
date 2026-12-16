#!/bin/bash
# Copyright (C) 2026 LWQ
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/cache
cp Resources/BarkStore.png .build/BarkStore.png
inputs=()
for file in Sources/*.swift; do
  if [[ "$file" != "Sources/main.swift" ]]; then inputs+=("$file"); fi
done
swiftc -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$PWD/.build/cache" "$@" "$PWD"/Tests/*.swift "${inputs[@]}" -lsqlite3 -o .build/PilotChecks
.build/PilotChecks
