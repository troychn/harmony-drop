#!/bin/bash
# 构建 release 二进制并组装成 build/星海互联.app，最后做签名与严格校验。
set -euo pipefail
cd "$(dirname "$0")/.."

BIN_NAME="HarmonyDrop"
APP_NAME="星海互联"
APP_DIR="build/$APP_NAME.app"

# 本机沙箱里 SwiftPM 的 clang 模块缓存不可写，缓存统一重定向到包内 .cache，
# 并用 --disable-sandbox 关闭 SwiftPM 的嵌套 sandbox-exec（否则清单编译会失败）。
export CLANG_MODULE_CACHE_PATH="$PWD/.cache/clang"
export SWIFT_MODULE_CACHE_PATH="$PWD/.cache/swift"
export TMPDIR="$PWD/.cache/tmp"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$SWIFT_MODULE_CACHE_PATH" "$TMPDIR"

echo "==> swift build -c release"
swift build -c release --disable-sandbox
BIN_PATH="$(swift build -c release --disable-sandbox --show-bin-path)"
echo "==> 产物目录: $BIN_PATH"

# 覆盖 .app 前先结束旧进程，否则运行中的旧实例会被系统直接 SIGKILL。
killall "$BIN_NAME" 2>/dev/null || true
sleep 0.3

echo "==> 组装 $APP_DIR"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH/$BIN_NAME" "$APP_DIR/Contents/MacOS/$BIN_NAME"
cp Resources/Info.plist "$APP_DIR/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP_DIR/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')"
if [ -n "$IDENTITY" ]; then
  echo "==> codesign: $IDENTITY"
  codesign --force --options runtime --sign "$IDENTITY" "$APP_DIR"
else
  echo "==> codesign: ad-hoc"
  codesign --force --sign - "$APP_DIR"
fi

echo "==> codesign --verify --strict"
codesign --verify --strict --verbose=2 "$APP_DIR"
echo "==> 完成: $(pwd)/$APP_DIR"
