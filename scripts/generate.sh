#!/bin/bash
# 生成 LuminaReader.xcodeproj。本机没有 XcodeGen 时，从它的官方发布页取编译好的版本（云端用，比 brew 快）。
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=2.49.1
if ! command -v xcodegen > /dev/null; then
  tools="$PWD/build/tools"
  mkdir -p "$tools"
  if curl -fsSL --retry 3 -o "$tools/xcodegen.zip" \
    "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"; then
    unzip -qo "$tools/xcodegen.zip" -d "$tools"
    export PATH="$tools/xcodegen/bin:$PATH"
  else
    brew install xcodegen
  fi
fi
xcodegen --version
xcodegen generate

# Xcode 26 起，编译 Metal 着色器的工具要单独下载；云端机器不一定预装。
if ! xcrun metal --version > /dev/null 2>&1; then
  xcodebuild -downloadComponent MetalToolchain | tail -2
fi
