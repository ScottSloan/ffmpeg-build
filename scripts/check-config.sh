#!/usr/bin/env bash
# configure 之后检查编译期的组件表：
#   1. config/configure.args 中每个 --enable-<类别>=a,b,c 的每个名字都真的启用了
#      （configure 遇到不存在的名字只会悄悄忽略，曾因此漏掉 .m4a 用的 ipod 封装器）
#   2. components.txt 中的每个必需组件都启用了
#   3. 许可证相关开关：GPL 开启，version3、nonfree 关闭；ffprobe、zlib、libmp3lame 开启
#
#   scripts/check-config.sh <FFmpeg 源码目录（已 configure）>
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/scripts/lib.sh"

FF=${1:?用法: check-config.sh <FFmpeg 源码目录>}
COMPONENTS_H=$FF/config_components.h
CONFIG_H=$FF/config.h
[ -f "$COMPONENTS_H" ] && [ -f "$CONFIG_H" ] || die "$FF 还没有 configure"

failed=0
check_component() { # <类别> <名字> <来源>
    local macro name=$2
    # FFmpeg 运行时叫 mov_text，configure 和 config_components.h 使用 movtext。
    if [ "$1" = encoder ] && [ "$name" = mov_text ]; then name=movtext; fi
    macro="CONFIG_$(upper "$name")_$(upper "$1")"
    if ! grep -q "^#define $macro 1\$" "$COMPONENTS_H"; then
        echo "缺少组件: $1 $2（$3）"
        failed=1
    fi
}

while IFS= read -r arg; do
    case "$arg" in
        --enable-*=*)
            kind=${arg#--enable-}; kind=${kind%%=*}
            names=${arg#*=}
            case "$kind" in
                demuxer|muxer|decoder|encoder|parser|bsf|filter|protocol) ;;
                *) continue ;;
            esac
            for name in $(echo "$names" | tr ',' ' '); do
                check_component "$kind" "$name" "configure.args"
            done
            ;;
    esac
done < <(read_args "$ROOT/config/configure.args")

while read -r kind name; do
    check_component "$kind" "$name" "components.txt"
done < <(read_components "$ROOT/components.txt")

check_flag() { # <宏> <期望值>
    if ! grep -q "^#define $1 $2\$" "$CONFIG_H"; then
        echo "config.h 中 $1 不是 $2"
        failed=1
    fi
}
check_flag CONFIG_GPL 1
check_flag CONFIG_VERSION3 0
check_flag CONFIG_NONFREE 0
check_flag CONFIG_FFMPEG 1
check_flag CONFIG_FFPROBE 1
check_flag CONFIG_FFPLAY 0
check_flag CONFIG_ZLIB 1
check_flag CONFIG_LIBMP3LAME 1

[ $failed -eq 0 ] || die "组件检查未通过"
log "编译期组件检查通过"
