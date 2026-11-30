#!/usr/bin/env bash
# 下载并校验构建所需的全部源码包，放到 <目录>（默认 sources/）。
#   FFmpeg：GPG 验签（签名者主密钥指纹必须等于 versions.env 中固定的值）+ 固定的 SHA-256，两项都要通过
#   zlib：固定的 SHA-256
#   LAME：仓库内的源码包，固定的 SHA-256
# 任何一项失败都以非零码退出。已经存在的文件不再下载，但照样重新校验。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$ROOT/scripts/lib.sh"
. "$ROOT/config/versions.env"

DEST=${1:-$ROOT/sources}
mkdir -p "$DEST"

fetch() {
    local url=$1 out=$2
    if [ -f "$out" ]; then
        log "已存在 $(basename "$out")，跳过下载"
        return
    fi
    log "下载 $url"
    curl -fsSL --retry 3 --retry-delay 5 -o "$out.part" "$url"
    mv "$out.part" "$out"
}

# fetch_pinned <输出文件> <固定 SHA-256> <地址...>：按顺序尝试各地址，只接受校验值一致的文件。
# 地址之间是镜像关系，校验值固定，多一个地址不会放松校验。不一致时打印大小与类型，方便排查
fetch_pinned() {
    local out=$1 sha=$2 url actual
    shift 2
    if [ -f "$out" ]; then
        log "已存在 $(basename "$out")，跳过下载"
        return
    fi
    for url in "$@"; do
        log "下载 $url"
        if ! curl -fsSL --retry 3 --retry-delay 5 -o "$out.part" "$url"; then
            log "下载失败：$url"
            continue
        fi
        actual=$(sha256_of "$out.part")
        if [ "$actual" = "$sha" ]; then
            mv "$out.part" "$out"
            return
        fi
        log "校验值不符：$url 返回 $(wc -c < "$out.part" | tr -d ' ') 字节，$(file -b "$out.part" 2>/dev/null | cut -c1-80)，SHA-256 $actual"
        rm -f "$out.part"
    done
    die "$(basename "$out")：所有地址都没有拿到 SHA-256 为 $sha 的文件"
}

ffmpeg_tar="$DEST/ffmpeg-$FFMPEG_VERSION.tar.xz"
fetch "$FFMPEG_URL" "$ffmpeg_tar"
fetch "$FFMPEG_URL.asc" "$ffmpeg_tar.asc"
# shellcheck disable=SC2086 # ZLIB_URLS 是空格分隔的地址列表
fetch_pinned "$DEST/zlib-$ZLIB_VERSION.tar.gz" "$ZLIB_SHA256" $ZLIB_URLS
cp -f "$ROOT/lame-$LAME_VERSION.tar.gz" "$DEST/"

# GPG：在临时 GNUPGHOME 中只导入入库的公钥，不受本机钥匙串影响
command -v gpg >/dev/null 2>&1 || die "需要 gpg 来校验 FFmpeg 源码包的签名"
gnupg=$(mktemp -d)
trap 'rm -rf "$gnupg"' EXIT
gpg --homedir "$gnupg" --batch --quiet --import "$ROOT/config/ffmpeg-devel.asc"
status=$(gpg --homedir "$gnupg" --batch --status-fd 1 --verify "$ffmpeg_tar.asc" "$ffmpeg_tar" 2>/dev/null || true)
echo "$status" | grep -q '^\[GNUPG:\] GOODSIG ' || die "FFmpeg 源码包的 GPG 签名无效"
# VALIDSIG 行的最后一个字段是签名者主密钥的指纹
signer=$(echo "$status" | awk '$2 == "VALIDSIG" { print $NF }')
[ "$signer" = "$FFMPEG_GPG_FINGERPRINT" ] || die "FFmpeg 源码包的签名者指纹不符：期望 ${FFMPEG_GPG_FINGERPRINT}，实际 ${signer:-无}"
log "ffmpeg-$FFMPEG_VERSION.tar.xz GPG 签名校验通过（${signer}）"

check_sha256 "$ffmpeg_tar" "$FFMPEG_SHA256"
check_sha256 "$DEST/zlib-$ZLIB_VERSION.tar.gz" "$ZLIB_SHA256"
check_sha256 "$DEST/lame-$LAME_VERSION.tar.gz" "$LAME_SHA256"
