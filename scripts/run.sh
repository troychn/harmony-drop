#!/bin/bash
# 构建并启动 App。
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/build.sh
echo "==> 启动 build/HarmonyDrop.app"
open build/HarmonyDrop.app
