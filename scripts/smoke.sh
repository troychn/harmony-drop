#!/bin/bash
# 冒烟测试：单条命令内起服务 → 全流程 curl → 杀进程 → 确认端口释放。
# 用法：bash scripts/smoke.sh
set -u
cd "$(dirname "$0")/.."

PORT=8848
BASE="http://127.0.0.1:$PORT"
ROOT="$PWD/.smoke"
APP="$PWD/build/HarmonyDrop.app/Contents/MacOS/HarmonyDrop"
LOG="$ROOT/app.log"
APP_PID=""

fail() {
  echo "FAIL: $1"
  exit 1
}

cleanup() {
  if [ -n "$APP_PID" ] && kill -0 "$APP_PID" 2>/dev/null; then
    kill -TERM "$APP_PID" 2>/dev/null
    wait "$APP_PID" 2>/dev/null
  fi
}
trap cleanup EXIT

rm -rf "$ROOT"
mkdir -p "$ROOT/share" "$ROOT/uploads"
# 两个假文件：12KB 的 mp3 与 300 字节说明文本，不碰真实音乐目录。
head -c 12288 /dev/zero | tr '\0' 'A' > "$ROOT/share/电台节目A.mp3"
head -c 300 /dev/zero | tr '\0' 'B' > "$ROOT/share/说明.txt"
head -c 2048 /dev/urandom > "$ROOT/upload.bin"

"$APP" --headless --share-path "$ROOT/share" --upload-path "$ROOT/uploads" --port "$PORT" > "$LOG" 2>&1 &
APP_PID=$!
sleep 2

echo "== 启动 =="
grep -E '^(READY|SHARE|UPLOAD|ERROR)' "$LOG"
TOKEN=$(sed -n 's/^READY .*token=\([a-z0-9]*\).*$/\1/p' "$LOG" | head -1)
[ -n "$TOKEN" ] || fail "未取到 token"

echo "== healthz =="
curl -s -o /dev/null -w 'HTTP %{http_code}\n' "$BASE/healthz"

echo "== /list =="
curl -s "$BASE/t/$TOKEN/list"
echo

MP3_ID=$(curl -s "$BASE/t/$TOKEN/list" | /usr/bin/python3 -c 'import sys,json;print([f["id"] for f in json.load(sys.stdin) if f["name"].endswith(".mp3")][0])')
[ -n "$MP3_ID" ] || fail "未取到 mp3 id"
echo "mp3 id=$MP3_ID"

echo "== 首页关键内容 =="
curl -s "$BASE/t/$TOKEN/" | grep -Eo '<title>[^<]*</title>|打包下载全部|上传到 Mac' | head -4

echo "== Range 下载 (bytes=0-99) =="
curl -s -D "$ROOT/range.head" -o "$ROOT/part.bin" -H 'Range: bytes=0-99' "$BASE/t/$TOKEN/f/$MP3_ID"
grep -E '^HTTP/1.1|^Content-Range|^Content-Length' "$ROOT/range.head" | tr -d '\r'
echo "落盘字节数: $(stat -f%z "$ROOT/part.bin")"

echo "== 越界 Range (bytes=99999-) 应 416 =="
curl -s -D - -o /dev/null -H 'Range: bytes=99999-' "$BASE/t/$TOKEN/f/$MP3_ID" | grep -E '^HTTP/1.1|^Content-Range' | tr -d '\r'

echo "== 整文件下载 =="
curl -s -o "$ROOT/full.bin" -w 'HTTP %{http_code} size=%{size_download}\n' "$BASE/t/$TOKEN/f/$MP3_ID"

echo "== 打包下载 all.zip =="
curl -s -o "$ROOT/all.zip" -w 'HTTP %{http_code} size=%{size_download}\n' "$BASE/t/$TOKEN/all.zip"
/usr/bin/python3 -c 'import sys,zipfile;z=zipfile.ZipFile(sys.argv[1]);print("names="+",".join(z.namelist()));print("crc_bad="+str(z.testzip()))' "$ROOT/all.zip"

echo "== 上传 2KB 文件 =="
curl -s -o "$ROOT/upload.html" -w 'HTTP %{http_code}\n' -F "file=@$ROOT/upload.bin;filename=测试 2KB.bin" "$BASE/t/$TOKEN/up"
grep -o '测试 2KB.bin' "$ROOT/upload.html" | head -1
ls -l "$ROOT/uploads"
UP_FILE=$(find "$ROOT/uploads" -type f -name '*.bin' | head -1)
[ -n "$UP_FILE" ] || fail "上传文件未落盘"
echo "落盘大小: $(stat -f%z "$UP_FILE") 字节"

echo "== 停止进程 =="
kill -TERM "$APP_PID"
wait "$APP_PID" 2>/dev/null
APP_PID=""
sleep 1
if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN > "$ROOT/lsof.txt" 2>/dev/null && [ -s "$ROOT/lsof.txt" ]; then
  cat "$ROOT/lsof.txt"
  fail "端口 $PORT 仍在监听"
fi
echo "端口 $PORT 已无监听"
echo "SMOKE OK"
