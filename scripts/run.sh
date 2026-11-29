#!/bin/bash
# 构建并启动 App。
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/build.sh
echo "==> 启动 build/星海互联.app"
open "build/星海互联.app"
