#!/usr/bin/env bash
# 把各平台的构建结果与源码包汇总成 Release 的附件，并生成 buildinfo.json、SHA256SUMS、NOTES.md。
#
#   scripts/assemble-release.sh <artifacts 目录> <输出目录>
#
# <artifacts 目录> 是 actions/download-artifact 不带 name 时的布局：
#   sources/  ffmpeg-<target>/（ffmpeg-<target>.zip|tar.xz、configure-<target>.txt、BUILDINFO-<target>.json）
# 需要 jq。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/scripts/lib.sh"
. "$ROOT/config/versions.env"

IN=${1:?用法: assemble-release.sh <artifacts 目录> <输出目录>}
OUT=${2:?用法: assemble-release.sh <artifacts 目录> <输出目录>}
TARGETS="x86_64-pc-windows-msvc x86_64-apple-darwin aarch64-apple-darwin x86_64-unknown-linux-musl aarch64-unknown-linux-musl"

rm -rf "$OUT"
mkdir -p "$OUT"

# 源码包：再核对一次，确保附上的就是构建用的那一份
for f in "ffmpeg-$FFMPEG_VERSION.tar.xz" "ffmpeg-$FFMPEG_VERSION.tar.xz.asc" "lame-$LAME_VERSION.tar.gz" "zlib-$ZLIB_VERSION.tar.gz"; do
    cp "$IN/sources/$f" "$OUT/"
done
check_sha256 "$OUT/ffmpeg-$FFMPEG_VERSION.tar.xz" "$FFMPEG_SHA256"
check_sha256 "$OUT/lame-$LAME_VERSION.tar.gz" "$LAME_SHA256"
check_sha256 "$OUT/zlib-$ZLIB_VERSION.tar.gz" "$ZLIB_SHA256"
tar -xJf "$OUT/ffmpeg-$FFMPEG_VERSION.tar.xz" -O "ffmpeg-$FFMPEG_VERSION/COPYING.GPLv2" > "$OUT/COPYING.GPLv2"

infos=()
for t in $TARGETS; do
    dir=$IN/ffmpeg-$t
    archive=
    for ext in zip tar.xz; do
        if [ -f "$dir/ffmpeg-$t.$ext" ]; then archive=$dir/ffmpeg-$t.$ext; fi
    done
    [ -n "$archive" ] || die "缺少 $t 的归档"
    cp "$archive" "$dir/configure-$t.txt" "$OUT/"
    name=$(basename "$archive")
    jq --arg archive "$name" --arg sha "$(sha256_of "$archive")" --arg size "$(wc -c < "$archive" | tr -d ' ')" \
        '{target, archive: $archive, archive_sha256: $sha, archive_size: ($size | tonumber), binaries,
          build_environment, configure_args, configuration}' \
        "$dir/BUILDINFO-$t.json" > "$OUT/.info-$t.json"
    infos+=("$OUT/.info-$t.json")
done

first=$IN/ffmpeg-x86_64-pc-windows-msvc/BUILDINFO-x86_64-pc-windows-msvc.json
jq -s --slurpfile base "$first" \
    '{tag: $base[0].tag, git_commit: $base[0].git_commit, run_url: $base[0].run_url,
      license: $base[0].license, sources: $base[0].sources, targets: .}' \
    "${infos[@]}" > "$OUT/buildinfo.json"
rm -f "${infos[@]}"

(
    cd "$OUT"
    files=$(ls | sort)
    for f in $files; do
        echo "$(sha256_of "$f")  $f"
    done > SHA256SUMS
)

tag=$(jq -r .tag "$OUT/buildinfo.json")
{
    echo "FFmpeg $FFMPEG_VERSION 精简构建，供 Bili23 Downloader 随包分发。每个归档内含 \`ffmpeg\` 与 \`ffprobe\`。"
    echo
    echo "构建记录：$(jq -r .run_url "$OUT/buildinfo.json")（commit \`$(jq -r .git_commit "$OUT/buildinfo.json")\`）"
    echo
    echo "| 归档 | 平台 | SHA-256 |"
    echo "| --- | --- | --- |"
    for t in $TARGETS; do
        jq -r '.targets[] | select(.target == "'"$t"'") | "| `\(.archive)` | \(.target) | `\(.archive_sha256)` |"' "$OUT/buildinfo.json"
    done
    echo
    echo "## 校验"
    echo
    echo '```sh'
    echo 'sha256sum -c SHA256SUMS --ignore-missing'
    echo '```'
    echo
    echo "## 许可证与源码"
    echo
    echo "以 \`--enable-gpl\` 构建（未启用 version3 / nonfree），整体按 **GPL-2.0-or-later** 分发，全文见 \`COPYING.GPLv2\`。"
    echo "静态链接 libmp3lame ${LAME_VERSION}（LGPL-2.0-or-later）；Windows 与 Linux 还静态链接了 zlib ${ZLIB_VERSION}（Zlib），macOS 使用系统的 libz。"
    echo
    echo "完整的对应源码就附在本 Release 中，未打任何补丁："
    echo
    echo "| 源码包 | SHA-256 |"
    echo "| --- | --- |"
    echo "| \`ffmpeg-$FFMPEG_VERSION.tar.xz\`（附官方签名 \`.asc\`，签名密钥 \`$FFMPEG_GPG_FINGERPRINT\`） | \`$FFMPEG_SHA256\` |"
    echo "| \`lame-$LAME_VERSION.tar.gz\` | \`$LAME_SHA256\` |"
    echo "| \`zlib-$ZLIB_VERSION.tar.gz\` | \`$ZLIB_SHA256\` |"
    echo
    echo "构建脚本见本仓库 ${tag:+tag \`$tag\` 下的 }\`build.sh\` 与 \`config/\`；各平台完整的 configure 参数见 \`configure-<target>.txt\`，构建环境见 \`buildinfo.json\`。"
} > "$OUT/NOTES.md"

log "Release 附件："
ls -l "$OUT"
cat "$OUT/SHA256SUMS"
