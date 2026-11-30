# 各脚本共用的函数。用法：. "$ROOT/scripts/lib.sh"
# 要兼容 macOS 自带的 bash 3.2：不用关联数组、大小写转换展开、mapfile。
# BSD sed 不认识回车符的转义写法，回车符统一用 tr -d 去掉。

die() { echo "错误: $*" >&2; exit 1; }
log() { echo "==> $*" >&2; }

sha256_of() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

# check_sha256 <文件> <期望值>
check_sha256() {
    local actual
    [ -f "$1" ] || die "找不到 $1"
    actual=$(sha256_of "$1")
    [ "$actual" = "$2" ] || die "$(basename "$1") 的 SHA-256 不符：期望 $2，实际 $actual"
    log "$(basename "$1") SHA-256 校验通过"
}

upper() { echo "$1" | tr '[:lower:]' '[:upper:]'; }

# 读取 configure.args，去掉注释与空行，每行输出一个参数
read_args() {
    tr -d '\r' < "$1" | sed -e '/^[[:space:]]*#/d' -e '/^[[:space:]]*$/d' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

# 读取 components.txt，每行输出 "<类别> <名字>"
read_components() {
    tr -d '\r' < "$1" | sed -e 's/#.*//' | awk 'NF >= 2 { for (i = 2; i <= NF; i++) print $1, $i }'
}

# JSON 字符串转义（参数里只可能出现反斜杠、双引号和制表符）
json_str() {
    printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g')"
}
