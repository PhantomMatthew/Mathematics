#!/bin/sh
# 下载 Noto Sans SC（可变字重 TTF，SIL OFL 1.1）到 assets/fonts/。
# 供 go generate（internal/fontdl）或 CI/离线环境手动执行；服务启动时缺失也会自动下载。
# 已存在且体积正常则跳过。
set -eu

DIR="$(cd "$(dirname "$0")" && pwd)/fonts"
FONT="$DIR/NotoSansSC-Regular.ttf"
MIN_SIZE=1048576

if [ -f "$FONT" ] && [ "$(stat -f%z "$FONT" 2>/dev/null || stat -c%s "$FONT")" -ge "$MIN_SIZE" ]; then
    echo "font exists: $FONT"
    exit 0
fi

mkdir -p "$DIR"
# jsdelivr 优先（GitHub 直连慢），github raw 兜底
for URL in \
    "https://cdn.jsdelivr.net/gh/google/fonts@main/ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf" \
    "https://raw.githubusercontent.com/google/fonts/main/ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf"
do
    echo "downloading: $URL"
    if curl -fsSL --max-time 300 -o "$FONT.tmp" "$URL"; then
        mv "$FONT.tmp" "$FONT"
        echo "saved: $FONT"
        exit 0
    fi
done
rm -f "$FONT.tmp"
echo "all font sources failed" >&2
exit 1
