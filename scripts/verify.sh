#!/usr/bin/env bash
# 产物的静态检查（不运行二进制，交叉编译的 Windows 产物也能查）：
#   Windows：PE 格式与架构；只依赖 Windows 自带的 DLL
#   Linux：  ELF 架构；没有 INTERP、没有 NEEDED，即全静态
#   macOS：  单一且正确的架构；只依赖 /usr/lib 与 /System 下的库；最低系统版本 = MACOSX_DEPLOYMENT_TARGET
#
#   scripts/verify.sh <target> [<包含 ffmpeg、ffprobe 的目录>]
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/scripts/lib.sh"
. "$ROOT/config/versions.env"

TARGET=${1:?用法: verify.sh <target> [目录]}
DIR=${2:-$ROOT/work/$TARGET/pkg/ffmpeg-$TARGET}
failed=0
fail() { echo "✗ $*"; failed=1; }
ok() { echo "✓ $*"; }

case "$TARGET" in
    x86_64-pc-windows-msvc)
        HOST=x86_64-w64-mingw32
        # Windows 自带的 DLL。漏了 -static 时会冒出 libgcc_s_seh-1.dll、libwinpthread-1.dll、
        # zlib1.dll 之类，用户机器上没有，FFmpeg 直接起不来
        allowed='^(kernel32|user32|advapi32|bcrypt|ole32|oleaut32|shell32|shlwapi|gdi32|psapi|secur32|ws2_32|ntdll|msvcrt|api-ms-win-[a-z0-9-]+)\.dll$'
        for bin in ffmpeg.exe ffprobe.exe; do
            f=$DIR/$bin
            [ -f "$f" ] || { fail "缺少 $bin"; continue; }
            format=$("$HOST-objdump" -f "$f" | awk '/file format/ {print $NF}')
            [ "$format" = pei-x86-64 ] && ok "$bin 格式 $format" || fail "$bin 格式是 ${format}，应为 pei-x86-64"
            dlls=$("$HOST-objdump" -p "$f" | awk '/DLL Name/ {print $3}')
            echo "  $bin 依赖：$(echo $dlls)"
            bad=$(echo "$dlls" | grep -viE "$allowed" || true)
            [ -z "$bad" ] && ok "$bin 只依赖系统 DLL" || fail "$bin 依赖非系统 DLL：$(echo $bad)"
        done
        ;;

    *-unknown-linux-musl)
        case "$TARGET" in
            x86_64-*) machine='Advanced Micro Devices X86-64' ;;
            aarch64-*) machine=AArch64 ;;
        esac
        for bin in ffmpeg ffprobe; do
            f=$DIR/$bin
            [ -f "$f" ] || { fail "缺少 $bin"; continue; }
            echo "  $(file -b "$f")"
            actual=$(readelf -hW "$f" | sed -n 's/^ *Machine: *//p')
            [ "$actual" = "$machine" ] && ok "$bin 架构 $actual" || fail "$bin 架构是 ${actual}，应为 $machine"
            # 先完整读出再匹配：pipefail 下 grep -q 提前退出会让 readelf 收到 SIGPIPE，结果反而被当成"没有"
            headers=$(readelf -lW "$f")
            if echo "$headers" | grep -q 'INTERP'; then fail "$bin 有动态链接器（INTERP），不是全静态"; else ok "$bin 没有 INTERP"; fi
            needed=$(readelf -dW "$f" 2>/dev/null | grep 'NEEDED' || true)
            [ -z "$needed" ] && ok "$bin 没有动态库依赖（NEEDED）" || fail "$bin 依赖动态库：$needed"
        done
        ;;

    *-apple-darwin)
        case "$TARGET" in
            x86_64-*) arch=x86_64 ;;
            aarch64-*) arch=arm64 ;;
        esac
        for bin in ffmpeg ffprobe; do
            f=$DIR/$bin
            [ -f "$f" ] || { fail "缺少 $bin"; continue; }
            archs=$(lipo -archs "$f")
            [ "$archs" = "$arch" ] && ok "$bin 架构 $archs" || fail "$bin 架构是 ${archs}，应为 $arch"
            libs=$(otool -L "$f" | tail -n +2 | awk '{print $1}')
            echo "  $bin 依赖：$(echo $libs)"
            bad=$(echo "$libs" | grep -vE '^(/usr/lib/|/System/)' || true)
            [ -z "$bad" ] && ok "$bin 只依赖系统库" || fail "$bin 依赖系统以外的库：$(echo $bad)"
            minos=$(otool -l "$f" | awk '/LC_BUILD_VERSION/ {found=1} found && $1 == "minos" && !done {print $2; done=1}')
            [ "$minos" = "$MACOSX_DEPLOYMENT_TARGET" ] && ok "$bin 最低系统版本 $minos" \
                || fail "$bin 最低系统版本是 ${minos:-未知}，应为 $MACOSX_DEPLOYMENT_TARGET"
        done
        ;;

    *) die "未知的 target：$TARGET" ;;
esac

[ $failed -eq 0 ] || die "$TARGET 静态检查未通过"
log "$TARGET 静态检查通过"
