#!/bin/bash
# 构建并安装到 /Applications（应用名「星海互联」），覆盖同名旧版本。
set -euo pipefail
cd "$(dirname "$0")/.."

bash scripts/build.sh

TARGET="/Applications/星海互联.app"
# 先把正在运行的实例结束，否则覆盖后旧进程仍占着 8848。
killall HarmonyDrop 2>/dev/null || true
sleep 0.3

# ditto 覆盖式拷贝：保留签名与资源分叉，不需要先删目录。
ditto "build/星海互联.app" "$TARGET"
touch "$TARGET"
codesign --verify --strict "$TARGET"

# 让 Finder / Dock 立即刷新图标与显示名（路径变了，LaunchServices 需要重新登记）。
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREGISTER" ]; then
  "$LSREGISTER" -f "$TARGET" 2>/dev/null || true
fi

echo "==> 已安装: $TARGET"
echo "==> 打开方式：访达 → 应用程序 → 星海互联（或 Spotlight 搜「星海互联」）"
