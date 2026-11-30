#!/usr/bin/env bash
# 生成功能冒烟用的输入样本。用的是系统里完整版的 ffmpeg（例如 Ubuntu 的 apt 包，带 lavfi、
# libx264、libx265），与被测的精简版无关。输入与 3.x 的 tests/ffmpeg_products.rs 一致。
#
#   scripts/make-fixtures.sh <输出目录>
set -euo pipefail

OUT=${1:?用法: make-fixtures.sh <输出目录>}
mkdir -p "$OUT"
cd "$OUT"

ff() { ffmpeg -hide_banner -loglevel error -y "$@"; }

src_v=(-f lavfi -i testsrc2=size=320x240:rate=25:duration=3)
src_a=(-f lavfi -i sine=frequency=440:sample_rate=48000:duration=3)
frag=(-movflags frag_keyframe+empty_moov+default_base_moof)

ff "${src_v[@]}" -c:v libx264 -pix_fmt yuv420p -g 25 "${frag[@]}" -f mp4 v_avc.m4s
ff "${src_v[@]}" -c:v libx265 -pix_fmt yuv420p -x265-params log-level=error -tag:v hev1 "${frag[@]}" -f mp4 v_hevc.m4s
ff "${src_a[@]}" -c:a aac -b:a 128k "${frag[@]}" -f mp4 a_aac.m4s
ff "${src_a[@]}" -c:a flac -strict -2 "${frag[@]}" -f mp4 a_flac.m4s
ff "${src_a[@]}" -c:a eac3 -ac 6 -movflags frag_keyframe+default_base_moof -f mp4 a_ec3.m4s
ff "${src_a[@]}" -c:a aac -b:a 128k -f mp4 a_aac.m4a
ff -f lavfi -i color=c=red:size=160x90 -frames:v 1 cover.jpg
ff -f lavfi -i color=c=blue:size=160x90 -frames:v 1 cover.png
ff -f lavfi -i color=c=green:size=160x90 -frames:v 1 -c:v libwebp cover.webp 2>/dev/null \
    || echo "（系统 ffmpeg 没有 libwebp，跳过 webp 封面样本）"
for part in part1 part2; do
    ff "${src_v[@]}" "${src_a[@]}" -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest "$part.flv"
done
# 计时用：5 分钟的立体声粉红噪声，比正弦波更接近真实的编码负载
ff -f lavfi -i anoisesrc=d=300:c=pink:r=48000 -ac 2 -c:a aac -b:a 192k -f mp4 a_long.m4a

ass() {
    cat <<EOF
[Script Info]
ScriptType: v4.00+
PlayResX: 320
PlayResY: 240

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,20,&H00FFFFFF,&H00FFFFFF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,10,10,10,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:00.50,0:00:02.00,Default,,0,0,0,,$1
EOF
}
ass "中文字幕" > sub_zh.ass
ass "弹幕" > danmaku.ass

cat > chapter.txt <<'EOF'
;FFMETADATA1

[CHAPTER]
TIMEBASE=1/1000
START=0
END=1000
title=第一章

[CHAPTER]
TIMEBASE=1/1000
START=1000
END=3000
title=第二章 \=转义
EOF

# concat 列表里的相对路径相对于列表文件所在目录
printf "file 'part1.flv'\nfile 'part2.flv'\n" > parts.txt

ls -l
