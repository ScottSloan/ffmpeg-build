#!/usr/bin/env bash
# 构建 ffmpeg 与 ffprobe，并打包成 Release 用的归档。本地和 CI 都调用这个脚本。
#
#   ./build.sh <target>
#
# target（按产物能直接给哪个 Rust target 使用来命名，见 README）：
#   x86_64-pc-windows-msvc      在 Linux 上用 mingw-w64 交叉编译（需要 mingw-w64、nasm）
#   x86_64-apple-darwin         在 Intel Mac 上原生编译（需要 Xcode 命令行工具、nasm）
#   aarch64-apple-darwin        在 Apple Silicon Mac 上原生编译
#   x86_64-unknown-linux-musl   在 x86_64 Linux 上用 Docker 运行 Alpine，musl 全静态
#   aarch64-unknown-linux-musl  在 arm64 Linux 上用 Docker 运行 Alpine，musl 全静态
#
# 源码包放在 sources/（或环境变量 SOURCES_DIR）。缺少时自动调用 scripts/fetch-sources.sh
# 下载并校验（需要 curl、gpg）；已有时只重新核对 SHA-256。
#
# 产物在 dist/：ffmpeg-<target>.zip|tar.xz、configure-<target>.txt、BUILDINFO-<target>.json。
# 中间文件在 work/<target>/，每次构建前清空。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
. "$ROOT/scripts/lib.sh"
. "$ROOT/config/versions.env"

TARGET=${1:-}
SRC=${SOURCES_DIR:-$ROOT/sources}
WORK=$ROOT/work/$TARGET
DEPS=$WORK/deps
DIST=$ROOT/dist
JOBS=$(nproc 2>/dev/null || sysctl -n hw.ncpu)
HOST=
EXE=

case "$TARGET" in
    x86_64-pc-windows-msvc)     PLATFORM=windows; MACHINE=x86_64; HOST=x86_64-w64-mingw32; EXE=.exe ;;
    x86_64-apple-darwin)        PLATFORM=macos; MACHINE=x86_64 ;;
    aarch64-apple-darwin)       PLATFORM=macos; MACHINE=arm64 ;;
    x86_64-unknown-linux-musl)  PLATFORM=linux; MACHINE=x86_64 ;;
    aarch64-unknown-linux-musl) PLATFORM=linux; MACHINE=aarch64 ;;
    *) die "用法: ./build.sh <target>（可选值见脚本开头的说明）" ;;
esac

# ---------- 源码 ----------

sources_present() {
    [ -f "$SRC/ffmpeg-$FFMPEG_VERSION.tar.xz" ] && [ -f "$SRC/zlib-$ZLIB_VERSION.tar.gz" ] \
        && [ -f "$SRC/lame-$LAME_VERSION.tar.gz" ]
}

if [ -z "${BUILD_IN_CONTAINER:-}" ]; then
    if sources_present; then
        log "使用已有的源码包：$SRC"
    else
        "$ROOT/scripts/fetch-sources.sh" "$SRC"
    fi
fi
check_sha256 "$SRC/ffmpeg-$FFMPEG_VERSION.tar.xz" "$FFMPEG_SHA256"
check_sha256 "$SRC/zlib-$ZLIB_VERSION.tar.gz" "$ZLIB_SHA256"
check_sha256 "$SRC/lame-$LAME_VERSION.tar.gz" "$LAME_SHA256"

# ---------- Linux：转到 Alpine 容器中执行 ----------

if [ "$PLATFORM" = linux ] && [ -z "${BUILD_IN_CONTAINER:-}" ]; then
    [ "$(uname -m)" = "$MACHINE" ] || die "$TARGET 需要在 $MACHINE 的 Linux 上构建（当前是 $(uname -m)）"
    command -v docker >/dev/null 2>&1 || die "Linux 构建需要 Docker"
    docker pull -q "$ALPINE_IMAGE" >/dev/null
    container=$(docker image inspect --format '{{index .RepoDigests 0}}' "$ALPINE_IMAGE")
    log "在容器 $container 中构建"
    packages="bash build-base xz tar"
    [ "$MACHINE" = x86_64 ] && packages="$packages nasm"
    # 源码目录可能不在仓库内（SOURCES_DIR），单独挂载
    docker run --rm \
        -v "$ROOT:/src" -v "$SRC:/sources:ro" -w /src \
        -e BUILD_IN_CONTAINER=1 -e SOURCES_DIR=/sources -e BUILD_CONTAINER="$container" \
        -e ImageOS -e ImageVersion -e RELEASE_TAG -e GIT_COMMIT="${GIT_COMMIT:-$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)}" \
        -e GITHUB_SERVER_URL -e GITHUB_REPOSITORY -e GITHUB_RUN_ID \
        "$ALPINE_IMAGE" \
        sh -c "apk add --no-cache -q $packages && bash ./build.sh $TARGET; status=\$?; chown -R $(id -u):$(id -g) work dist 2>/dev/null; exit \$status"
    exit 0
fi

# ---------- 工具链 ----------

OPT_CFLAGS="-O3 -fomit-frame-pointer -pipe"
PLATFORM_ARGS=()
case "$PLATFORM" in
    windows)
        command -v "$HOST-gcc" >/dev/null 2>&1 || die "找不到 $HOST-gcc（apt install mingw-w64）"
        CC_VERSION=$("$HOST-gcc" --version | sed -n 1p)
        PLATFORM_ARGS=(--cross-prefix="$HOST-" --arch=x86_64 --target-os=mingw32
                       --extra-ldflags=-static --extra-ldflags=-static-libgcc)
        ;;
    macos)
        [ "$(uname -m)" = "$MACHINE" ] || die "$TARGET 需要在 $MACHINE 的 Mac 上构建（当前是 $(uname -m)）"
        export MACOSX_DEPLOYMENT_TARGET
        OPT_CFLAGS="$OPT_CFLAGS -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
        CC_VERSION=$(cc --version | sed -n 1p)
        PLATFORM_ARGS=(--extra-cflags="-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
                       --extra-ldflags="-mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET")
        ;;
    linux)
        [ -f /etc/alpine-release ] || log "警告：不在 Alpine 中，产物不一定是 musl 全静态"
        CC_VERSION=$(gcc --version | sed -n 1p)
        PLATFORM_ARGS=(--extra-ldflags=-static)
        ;;
esac
if [ "$MACHINE" = x86_64 ]; then
    command -v nasm >/dev/null 2>&1 || die "x86_64 构建需要 nasm"
fi

rm -rf "$WORK"
mkdir -p "$WORK" "$DEPS" "$DIST"
cd "$WORK"
tar -xf "$SRC/ffmpeg-$FFMPEG_VERSION.tar.xz"
tar -xzf "$SRC/lame-$LAME_VERSION.tar.gz"
tar -xzf "$SRC/zlib-$ZLIB_VERSION.tar.gz"

# ---------- zlib（macOS 用系统自带的 libz） ----------

if [ "$PLATFORM" != macos ]; then
    log "编译 zlib $ZLIB_VERSION"
    (
        cd "zlib-$ZLIB_VERSION"
        if [ -n "$HOST" ]; then export CHOST=$HOST; fi
        CFLAGS="-O3 -pipe" ./configure --static --prefix="$DEPS" >/dev/null
        make -j"$JOBS" libz.a >/dev/null
        make install >/dev/null
    )
fi

# ---------- libmp3lame ----------

log "编译 libmp3lame $LAME_VERSION"
(
    cd "lame-$LAME_VERSION"
    lame_args=(--prefix="$DEPS" --disable-shared --enable-static --disable-frontend --disable-dependency-tracking)
    if [ -n "$HOST" ]; then lame_args+=(--host="$HOST"); fi
    # LAME 3.100 附带的 config.guess 是 2015 年的，Linux 上直接告诉它构建平台
    if [ "$PLATFORM" = linux ]; then lame_args+=(--build="$(gcc -dumpmachine)"); fi
    ./configure "${lame_args[@]}" CFLAGS="$OPT_CFLAGS" >/dev/null
    grep -m1 '^CFLAGS' libmp3lame/Makefile
    make -j"$JOBS" >/dev/null
    make install >/dev/null
)

# ---------- FFmpeg ----------

COMMON_ARGS=()
while IFS= read -r arg; do COMMON_ARGS+=("$arg"); done < <(read_args "$ROOT/config/configure.args")

CONFIGURE_ARGS=("${COMMON_ARGS[@]}" "${PLATFORM_ARGS[@]}"
    --prefix="$WORK/install"
    --extra-cflags="-I$DEPS/include"
    --extra-ldflags="-L$DEPS/lib")

FF=$WORK/ffmpeg-$FFMPEG_VERSION
log "configure FFmpeg $FFMPEG_VERSION"
printf '%s\n' "${CONFIGURE_ARGS[@]}"
(cd "$FF" && ./configure "${CONFIGURE_ARGS[@]}") > "$WORK/configure.log" 2>&1 || {
    tail -50 "$FF/ffbuild/config.log" 2>/dev/null || cat "$WORK/configure.log"
    die "FFmpeg configure 失败"
}
grep -i 'warning' "$WORK/configure.log" || true

"$ROOT/scripts/check-config.sh" "$FF"

log "编译 FFmpeg"
make -C "$FF" -j"$JOBS" >/dev/null

# ---------- 打包 ----------

PKG=ffmpeg-$TARGET
STAGE=$WORK/pkg/$PKG
mkdir -p "$STAGE"
cp "$FF/ffmpeg$EXE" "$FF/ffprobe$EXE" "$STAGE/"
cp "$FF/COPYING.GPLv2" "$STAGE/COPYING.GPLv2"
cp "lame-$LAME_VERSION/COPYING" "$STAGE/COPYING.LAME"
if [ "$PLATFORM" != macos ]; then cp "zlib-$ZLIB_VERSION/LICENSE" "$STAGE/LICENSE.zlib"; fi

REPO_URL=${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-ScottSloan/ffmpeg-build}
GIT_COMMIT=${GIT_COMMIT:-$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)}
if [ -n "${RELEASE_TAG:-}" ]; then
    SOURCE_URL=$REPO_URL/releases/tag/$RELEASE_TAG
else
    SOURCE_URL="$REPO_URL/tree/${GIT_COMMIT}（非正式构建，源码包见 versions.env 中的地址）"
fi

if [ "$PLATFORM" = macos ]; then
    zlib_line="- zlib：使用 macOS 系统自带的 /usr/lib/libz（系统库，不随本产物分发）"
else
    zlib_line="- zlib ${ZLIB_VERSION}（Zlib 许可，见 LICENSE.zlib），静态链接"
fi

cat > "$STAGE/LICENSE.md" <<EOF
# 许可证 / License

本目录中的 \`ffmpeg\`、\`ffprobe\` 由 $REPO_URL 构建，基于 FFmpeg ${FFMPEG_VERSION}。

构建时启用了 \`--enable-gpl\`，没有启用 \`--enable-version3\` 和 \`--enable-nonfree\`，
因此本产物整体按 **GNU 通用公共许可证第 2 版或（由你选择）任何更新的版本**
（SPDX：\`GPL-2.0-or-later\`）分发，全文见 \`COPYING.GPLv2\`。

静态链接的第三方库：

- libmp3lame ${LAME_VERSION}（GNU LGPL 第 2 版或更新版本，见 \`COPYING.LAME\`）
$zlib_line

## 对应源码 / Corresponding source

完整的对应源码（FFmpeg、LAME、zlib 的源码包，构建脚本与 configure 参数）见：

$SOURCE_URL

| 源码包 | SHA-256 |
| --- | --- |
| ffmpeg-$FFMPEG_VERSION.tar.xz | $FFMPEG_SHA256 |
| lame-$LAME_VERSION.tar.gz | $LAME_SHA256 |
| zlib-$ZLIB_VERSION.tar.gz | $ZLIB_SHA256 |

未对上游源码打任何补丁。完整的 configure 参数与构建环境见 \`BUILDINFO.json\`。

This build of FFmpeg is licensed under the GPL-2.0-or-later. The complete corresponding
source code is available at the URL above.
EOF

CONFIGURATION=$(sed -n 's/^#define FFMPEG_CONFIGURATION "\(.*\)"$/\1/p' "$FF/config.h")

{
    echo "{"
    echo "  \"target\": $(json_str "$TARGET"),"
    echo "  \"tag\": $(json_str "${RELEASE_TAG:-}"),"
    echo "  \"git_commit\": $(json_str "$GIT_COMMIT"),"
    echo "  \"run_url\": $(json_str "${GITHUB_RUN_ID:+$REPO_URL/actions/runs/$GITHUB_RUN_ID}"),"
    echo "  \"license\": \"GPL-2.0-or-later\","
    echo "  \"sources\": {"
    echo "    \"ffmpeg\": {\"version\": $(json_str "$FFMPEG_VERSION"), \"url\": $(json_str "$FFMPEG_URL"), \"sha256\": $(json_str "$FFMPEG_SHA256"), \"gpg_fingerprint\": $(json_str "$FFMPEG_GPG_FINGERPRINT")},"
    echo "    \"lame\": {\"version\": $(json_str "$LAME_VERSION"), \"sha256\": $(json_str "$LAME_SHA256")},"
    if [ "$PLATFORM" = macos ]; then
        echo "    \"zlib\": {\"version\": \"system\"}"
    else
        echo "    \"zlib\": {\"version\": $(json_str "$ZLIB_VERSION"), \"url\": $(json_str "$ZLIB_URL"), \"sha256\": $(json_str "$ZLIB_SHA256")}"
    fi
    echo "  },"
    echo "  \"build_environment\": {"
    echo "    \"runner_image\": $(json_str "${ImageOS:-} ${ImageVersion:-}"),"
    echo "    \"container\": $(json_str "${BUILD_CONTAINER:-}"),"
    echo "    \"os\": $(json_str "$(uname -srm)"),"
    echo "    \"compiler\": $(json_str "$CC_VERSION"),"
    echo "    \"macos_deployment_target\": $(json_str "$([ "$PLATFORM" = macos ] && echo "$MACOSX_DEPLOYMENT_TARGET")")"
    echo "  },"
    echo "  \"configure_args\": ["
    n=${#CONFIGURE_ARGS[@]}; i=0
    for a in "${CONFIGURE_ARGS[@]}"; do
        i=$((i + 1)); sep=,; [ $i -eq $n ] && sep=
        echo "    $(json_str "$a")$sep"
    done
    echo "  ],"
    echo "  \"configuration\": $(json_str "$CONFIGURATION"),"
    echo "  \"binaries\": {"
    echo "    \"ffmpeg$EXE\": $(json_str "$(sha256_of "$STAGE/ffmpeg$EXE")"),"
    echo "    \"ffprobe$EXE\": $(json_str "$(sha256_of "$STAGE/ffprobe$EXE")")"
    echo "  }"
    echo "}"
} > "$STAGE/BUILDINFO.json"

cp "$STAGE/BUILDINFO.json" "$DIST/BUILDINFO-$TARGET.json"
{
    echo "# FFmpeg $FFMPEG_VERSION configure 参数（${TARGET}）"
    printf '%s\n' "${CONFIGURE_ARGS[@]}"
} > "$DIST/configure-$TARGET.txt"

rm -f "$DIST/$PKG.zip" "$DIST/$PKG.tar.xz"
if [ "$PLATFORM" = windows ]; then
    (cd "$WORK/pkg" && zip -qr -X "$DIST/$PKG.zip" "$PKG")
    ARCHIVE=$DIST/$PKG.zip
else
    tar -cJf "$DIST/$PKG.tar.xz" -C "$WORK/pkg" "$PKG"
    ARCHIVE=$DIST/$PKG.tar.xz
fi

log "完成：$ARCHIVE"
ls -l "$STAGE" "$ARCHIVE"
