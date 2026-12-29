#!/usr/bin/env bash
# 运行期检查与功能冒烟，在能运行产物的机器上执行（Windows 产物在 Windows runner 上用 Git Bash 运行）。
#   1. ffmpeg / ffprobe 能运行，版本与 configure 参数和 BUILDINFO.json 一致
#   2. ffmpeg -L 显示 GPL 第 2 版或更新版本
#   3. components.txt 中的组件在运行期的列表里都有（parser 没有列表命令，只在编译期检查）
#   4. 照搬 3.x（crates/media/src/ffmpeg.rs）构造的 argv 执行合并、封面、字幕、章节、FLV 分段、
#      m4a 转 mp3、音频重封装，再用本次构建的 ffprobe -print_format json 检查产物
#
#   scripts/smoke.sh <包含 ffmpeg、ffprobe、BUILDINFO.json 的目录> <fixtures 目录>
#
# 需要 jq。要兼容 macOS 自带的 bash 3.2。
set -eo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/scripts/lib.sh"
. "$ROOT/config/versions.env"

BIN=$(cd "${1:?用法: smoke.sh <产物目录> <fixtures 目录>}" && pwd)
FIXTURES=$(cd "${2:?用法: smoke.sh <产物目录> <fixtures 目录>}" && pwd)
command -v jq >/dev/null 2>&1 || die "需要 jq"

EXE=
[ -f "$BIN/ffmpeg.exe" ] && EXE=.exe
FFMPEG=$BIN/ffmpeg$EXE
FFPROBE=$BIN/ffprobe$EXE
[ -x "$FFMPEG" ] && [ -x "$FFPROBE" ] || die "$BIN 中没有可执行的 ffmpeg$EXE / ffprobe$EXE"

# Git Bash 会把看起来像路径的参数改写成 Windows 路径，这里的参数都是相对路径，关掉改写
export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'

failed=0
fail() { echo "✗ $*"; failed=1; }
ok() { echo "✓ $*"; }
now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }

# ---------- 1. 版本与参数 ----------

version=$("$FFMPEG" -hide_banner -version | tr -d '\r')
echo "$version" | sed -n 1p
echo "$version" | sed -n 1p | grep -q "^ffmpeg version $FFMPEG_VERSION " \
    && ok "ffmpeg 版本 $FFMPEG_VERSION" || fail "ffmpeg 版本不是 $FFMPEG_VERSION"
probe_version=$("$FFPROBE" -hide_banner -version | tr -d '\r' | sed -n 1p)
echo "$probe_version" | grep -q "^ffprobe version $FFMPEG_VERSION " \
    && ok "ffprobe -version 可以运行（${FFMPEG_VERSION}）" || fail "ffprobe -version 异常：$probe_version"

if [ -f "$BIN/BUILDINFO.json" ]; then
    expected=$(tr -d '\r' < "$BIN/BUILDINFO.json" | jq -r .configuration)
    actual=$(echo "$version" | sed -n 's/^configuration: //p')
    [ "$actual" = "$expected" ] && ok "configuration 与 BUILDINFO.json 一致" \
        || fail "configuration 与 BUILDINFO.json 不一致：$actual"
    for bin in ffmpeg ffprobe; do
        want=$(tr -d '\r' < "$BIN/BUILDINFO.json" | jq -r --arg k "$bin$EXE" '.binaries[$k]')
        [ "$(sha256_of "$BIN/$bin$EXE")" = "$want" ] && ok "$bin$EXE 的 SHA-256 与 BUILDINFO.json 一致" \
            || fail "$bin$EXE 的 SHA-256 与 BUILDINFO.json 不一致"
    done
else
    fail "缺少 BUILDINFO.json"
fi

# ---------- 2. 许可证 ----------

license=$("$FFMPEG" -hide_banner -L | tr -d '\r' | tr '\n' ' ' | tr -s ' ')
if echo "$license" | grep -q 'GNU General Public License' \
    && echo "$license" | grep -q 'either version 2 of the License, or (at your option) any later version' \
    && ! echo "$license" | grep -q 'Lesser'; then
    ok "ffmpeg -L：GPL-2.0-or-later"
else
    fail "ffmpeg -L 不是 GPL-2.0-or-later：$license"
fi

# ---------- 3. 运行期组件 ----------

list_names() { # <类别>
    case "$1" in
        demuxer|muxer|decoder|encoder)
            # 分隔线（--- 或 ------）之后每行的第 2 列，封装格式可能是逗号分隔的多个名字
            "$FFMPEG" -hide_banner "-${1}s" | tr -d '\r' \
                | awk 'f { n = split($2, a, ","); for (i = 1; i <= n; i++) print a[i] } /^ *-+ *$/ { f = 1 }' ;;
        filter) "$FFMPEG" -hide_banner -filters | tr -d '\r' | awk '{print $2}' ;;
        bsf) "$FFMPEG" -hide_banner -bsfs | tr -d '\r' | awk 'NR > 1 {print $1}' ;;
        protocol) "$FFMPEG" -hide_banner -protocols | tr -d '\r' | awk '{print $1}' ;;
    esac
}
cache_kind=
cache_names=
while read -r kind name; do
    [ "$kind" = parser ] && continue
    if [ "$kind" != "$cache_kind" ]; then
        cache_kind=$kind
        cache_names=$(list_names "$kind")
    fi
    echo "$cache_names" | grep -qx "$name" || fail "运行期缺少组件：$kind $name"
done < <(read_components "$ROOT/components.txt")
[ $failed -eq 0 ] && ok "运行期组件与 components.txt 一致"

# ---------- 4. 功能冒烟 ----------

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cp "$FIXTURES"/* "$WORK/"
cd "$WORK"
mkdir -p out

probe_json() {
    "$FFPROBE" -v error -print_format json -show_format -show_streams -show_chapters "$1" | tr -d '\r'
}

# expect <场景> <产物> <jq 条件>
expect() {
    local json
    if [ ! -s "$2" ]; then fail "$1：没有生成 $2"; return; fi
    if ! json=$(probe_json "$2"); then fail "$1：ffprobe 读取 $2 失败"; return; fi
    if echo "$json" | jq -e "$3" >/dev/null; then
        ok "$1"
    else
        fail "$1：产物不符合预期（$3）"
        echo "$json" | jq -c '{format: .format.format_name, streams: [.streams[] | {codec_type, codec_name, codec_tag_string, disposition: .disposition.attached_pic, tags}], chapters: [.chapters[].tags.title]}' || true
    fi
}

# 照搬 crates/media/src/ffmpeg.rs 的 Command：输入依次编号，参数按调用顺序追加
reset_cmd() { INPUTS=(); PARAMS=(); NIN=0; COVER=; CHAPTER=; SUBS=(); }
add_input() { # <路径> [选项...]
    local path=$1; shift
    INPUTS+=("$@" -i "$path")
    IDX=$NIN
    NIN=$((NIN + 1))
}
add_maps() { local m; for m in "$@"; do PARAMS+=(-map "$m"); done; }

# extras <matroska:0|1> <主流映射...>，读取 COVER、CHAPTER、SUBS（"文件|标题|语言|是否默认"）
extras() {
    local mkv=$1; shift
    if [ -n "$COVER" ]; then
        add_maps "$@"
        if [ "$mkv" = 1 ]; then
            local ext mime
            ext=$(echo "${COVER##*.}" | tr '[:upper:]' '[:lower:]')
            case "$ext" in
                png) mime=image/png ;; webp) mime=image/webp ;; avif) mime=image/avif ;; *) mime=image/jpeg ;;
            esac
            PARAMS+=(-attach "$COVER" -metadata:s:t:0 "mimetype=$mime" -metadata:s:t:0 "filename=cover.$ext")
        else
            add_input "$COVER"
            PARAMS+=(-map "$IDX:v:0" -c:v:1 png -disposition:v:1 attached_pic -pix_fmt:v:1 rgba)
        fi
    elif [ ${#SUBS[@]} -gt 0 ]; then
        add_maps "$@"
    fi
    if [ ${#SUBS[@]} -gt 0 ]; then
        local i=0 s file title lang def
        for s in "${SUBS[@]}"; do
            file=${s%%|*}; s=${s#*|}
            title=${s%%|*}; s=${s#*|}
            lang=${s%%|*}; def=${s#*|}
            add_input "$file"
            PARAMS+=(-map "$IDX:s:0")
            if [ -n "$title" ]; then
                if [ "$mkv" = 1 ]; then PARAMS+=("-metadata:s:s:$i" "title=$title")
                else PARAMS+=("-metadata:s:s:$i" "handler_name=$title"); fi
            fi
            if [ -n "$lang" ]; then PARAMS+=("-metadata:s:s:$i" "language=$lang"); fi
            if [ "$def" = 1 ]; then PARAMS+=("-disposition:s:$i" default); else PARAMS+=("-disposition:s:$i" 0); fi
            i=$((i + 1))
        done
        if [ "$mkv" = 1 ]; then PARAMS+=(-c:s copy); else PARAMS+=(-c:s mov_text); fi
    fi
    if [ -n "$CHAPTER" ]; then
        add_input "$CHAPTER" -f ffmetadata
        PARAMS+=(-map_chapters "$IDX")
    fi
}

run_cmd() { # <输出>
    if ! "$FFMPEG" -hide_banner -loglevel error -y ${INPUTS[@]+"${INPUTS[@]}"} ${PARAMS[@]+"${PARAMS[@]}"} "$1" </dev/null; then
        fail "ffmpeg 执行失败：-y ${INPUTS[*]} ${PARAMS[*]} $1"
    fi
}

is_mkv() { case "$1" in *.mkv|*.MKV) echo 1 ;; *) echo 0 ;; esac; }

merge_video_audio() { # <视频> <音频> <输出> <hevc:0|1>
    local mkv
    mkv=$(is_mkv "$3")
    add_input "$1"
    add_input "$2"
    PARAMS+=(-c:v copy -c:a copy -strict unofficial)
    if [ "$mkv" = 1 ] && [ "$4" = 1 ]; then PARAMS+=(-tag:v:0 hvc1); fi
    extras "$mkv" 0:v:0 1:a:0
    run_cmd "$3"
}

merge_video_parts() { # <列表文件> <输出>
    add_input "$1" -f concat -safe 0
    PARAMS+=(-c:v copy -c:a copy -strict unofficial)
    extras "$(is_mkv "$2")" 0:v:0 '0:a?'
    run_cmd "$2"
}

convert_m4a_to_mp3() { add_input "$1"; PARAMS+=(-c:a libmp3lame -q:a 2); run_cmd "$2"; }

remux_audio() { # <输入> <输出>
    add_input "$1"
    PARAMS+=(-c copy -movflags +faststart -strict unofficial)
    case "$2" in
        *.m4a) PARAMS+=(-f mp4) ;; *.flac) PARAMS+=(-f flac) ;; *.ec3) PARAMS+=(-f eac3) ;;
    esac
    run_cmd "$2"
}

SUB_ZH='sub_zh.ass|中文|chi|1'
SUB_DM='danmaku.ass|弹幕|chi|0'
# MP4 的章节会多出一路 data 流（QuickTime 章节文本轨），比较编解码器时排除
codecs() { echo "([.streams[] | select(.codec_type != \"data\") | .codec_name] | sort) == ($1 | sort)"; }
subs_ok='([.streams[] | select(.codec_type == "subtitle")] | length == 2
    and .[0].codec_name == "ass" and .[0].tags.title == "中文" and .[0].tags.language == "chi"
    and .[0].disposition.default == 1 and .[1].tags.title == "弹幕" and .[1].disposition.default == 0)'
chapters_ok='(.chapters | length == 2 and .[0].tags.title == "第一章" and .[1].tags.title == "第二章 =转义")'
mp4_cover_ok='([.streams[] | select(.codec_name == "png")] | length == 1 and .[0].disposition.attached_pic == 1 and .[0].pix_fmt == "rgba")'
# Matroska 的图片附件读回来是一路 attached_pic 视频流，按 mimetype 标签找
mkv_cover_ok() { echo "([.streams[] | select(.tags.mimetype != null)] | length == 1 and .[0].tags.mimetype == \"$1\" and .[0].tags.filename == \"$2\")"; }

reset_cmd; merge_video_audio v_avc.m4s a_aac.m4s out/a.mp4 0
expect merge_avc_aac_mp4 out/a.mp4 "$(codecs '["h264","aac"]')"

reset_cmd; merge_video_audio v_hevc.m4s a_aac.m4s out/h.mp4 1
expect merge_hevc_aac_mp4 out/h.mp4 "$(codecs '["hevc","aac"]')"

reset_cmd; merge_video_audio v_hevc.m4s a_flac.m4s out/hf.mkv 1
expect merge_hevc_flac_mkv out/hf.mkv "$(codecs '["hevc","flac"]') and .format.format_name == \"matroska,webm\""

reset_cmd; merge_video_audio v_avc.m4s a_ec3.m4s out/e.mp4 0
expect merge_avc_ec3_mp4 out/e.mp4 "$(codecs '["h264","eac3"]')"

reset_cmd; COVER=cover.jpg; merge_video_audio v_avc.m4s a_aac.m4s out/c.mp4 0
expect cover_jpg_mp4 out/c.mp4 "$(codecs '["h264","aac","png"]') and $mp4_cover_ok"

if [ -f cover.webp ]; then
    reset_cmd; COVER=cover.webp; merge_video_audio v_avc.m4s a_aac.m4s out/cw.mp4 0
    expect cover_webp_mp4 out/cw.mp4 "$(codecs '["h264","aac","png"]') and $mp4_cover_ok"
fi

reset_cmd; COVER=cover.png; merge_video_audio v_avc.m4s a_aac.m4s out/c.mkv 0
expect cover_png_mkv out/c.mkv "$(mkv_cover_ok image/png cover.png)"

reset_cmd; SUBS=("$SUB_ZH" "$SUB_DM"); merge_video_audio v_avc.m4s a_aac.m4s out/s.mkv 0
expect subtitles_mkv out/s.mkv "$subs_ok"

reset_cmd; SUBS=("$SUB_ZH"); merge_video_audio v_avc.m4s a_aac.m4s out/s.mp4 0
expect subtitles_mp4 out/s.mp4 '([.streams[] | select(.codec_type == "subtitle")] | length == 1
    and .[0].codec_name == "mov_text" and .[0].tags.language == "chi"
    and .[0].tags.handler_name == "中文" and .[0].disposition.default == 1)'

reset_cmd; CHAPTER=chapter.txt; merge_video_audio v_avc.m4s a_aac.m4s out/ch.mp4 0
expect chapters_mp4 out/ch.mp4 "$chapters_ok"

reset_cmd; CHAPTER=chapter.txt; merge_video_audio v_avc.m4s a_aac.m4s out/ch.mkv 0
expect chapters_mkv out/ch.mkv "$chapters_ok"

# 文件名用中文，顺带检查非 ASCII 路径（Windows 上 msvcrt 版本尤其要验证）
reset_cmd; COVER=cover.jpg; CHAPTER=chapter.txt; SUBS=("$SUB_ZH" "$SUB_DM")
merge_video_audio v_hevc.m4s a_aac.m4s "out/全部 合并.mkv" 1
expect all_in_mkv "out/全部 合并.mkv" "$(codecs '["hevc","aac","ass","ass","mjpeg"]') and $subs_ok and $chapters_ok and $(mkv_cover_ok image/jpeg cover.jpg)"

reset_cmd; COVER=cover.png; CHAPTER=chapter.txt; merge_video_audio v_avc.m4s a_aac.m4s out/all.mp4 0
expect all_in_mp4 out/all.mp4 "$(codecs '["h264","aac","png"]') and $mp4_cover_ok and $chapters_ok"

reset_cmd; merge_video_parts parts.txt out/p.mp4
expect flv_parts_mp4 out/p.mp4 "$(codecs '["h264","aac"]') and (.format.duration | tonumber) > 5.5"

reset_cmd; COVER=cover.jpg; CHAPTER=chapter.txt; merge_video_parts parts.txt out/p.mkv
expect flv_parts_cover_mkv out/p.mkv "$(codecs '["h264","aac","mjpeg"]') and $chapters_ok and $(mkv_cover_ok image/jpeg cover.jpg)"

reset_cmd; convert_m4a_to_mp3 a_aac.m4a out/a.mp3
expect m4a_to_mp3 out/a.mp3 "$(codecs '["mp3"]') and .format.format_name == \"mp3\""

reset_cmd; remux_audio a_flac.m4s out/r.flac
expect remux_flac out/r.flac "$(codecs '["flac"]') and .format.format_name == \"flac\""

reset_cmd; remux_audio a_ec3.m4s out/r.ec3
expect remux_ec3 out/r.ec3 "$(codecs '["eac3"]') and .format.format_name == \"eac3\""

reset_cmd; remux_audio a_aac.m4s out/r.m4a
expect remux_m4a out/r.m4a "$(codecs '["aac"]') and (.format.format_name | startswith(\"mov,mp4,m4a\"))"

# 计时：5 分钟音频 m4a 转 mp3（libmp3lame 是这里唯一的计算密集型操作）
start=$(now)
reset_cmd; convert_m4a_to_mp3 a_long.m4a out/long.mp3
end=$(now)
expect m4a_to_mp3_300s out/long.mp3 "$(codecs '["mp3"]') and (.format.duration | tonumber) > 299"
echo "  m4a→mp3（300 秒音频）耗时 $(awk -v a="$start" -v b="$end" 'BEGIN { printf "%.2f", b - a }') 秒"

[ $failed -eq 0 ] || die "运行期检查未通过"
log "运行期检查与功能冒烟全部通过"
