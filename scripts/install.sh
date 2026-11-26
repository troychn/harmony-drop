#!/bin/bash
# 构建并安装到 /Applications（应用名「互传台」），覆盖同名旧版本。
set -euo pipefail
cd "$(dirname "$0")/.."

bash scripts/build.sh

TARGET="/Applications/互传台.app"
# 先把正在运行的实例结束，否则覆盖后旧进程仍占着 8848。
killall HarmonyDrop 2>/dev/null || true
sleep 0.3

# ditto 覆盖式拷贝：保留签名与资源分叉，不需要先删目录。
ditto build/HarmonyDrop.app "$TARGET"
touch "$TARGET"
codesign --verify --strict "$TARGET"

echo "==> 已安装: $TARGET"
echo "==> 打开方式：访达 → 应用程序 → 互传台（或 Spotlight 搜「互传台」）"
