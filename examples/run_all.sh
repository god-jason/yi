#!/usr/bin/env bash
# ============================================================================
# YI 示例全量测试：编译并运行 examples 下的全部示例，逐一对比期望输出。
#
# 用法：
#   bash examples/run_all.sh            编译 + 运行 + 与 expect/<名字>.expect 比对
#   bash examples/run_all.sh --update   重新生成期望输出（首次或有意变更时使用）
#   bash examples/run_all.sh --keep     保留中间产物（默认保留在 examples/build）
#
# 说明：
#   * 只收录跨平台可运行的示例（examples/ 根目录下带平台后缀的示例单独测试）；
#   * 每个示例都在仓库根目录编译（运行时按相对路径找 modules/）；
#   * 失败时打印编译日志或输出差异的前若干行。
# ============================================================================
set -u
cd "$(dirname "$0")/.." || exit 1

YI=${YI:-./bin/y.exe}
if [ ! -x "$YI" ]; then
    YI=./old/build/y.exe
fi
if [ ! -x "$YI" ]; then
    echo "缺少 bin/y.exe：请先构建编译器（bash build.sh）"
    exit 1
fi

LIB="modules/core/array_ext.y \
modules/core/string_ext.y \
modules/core/sort_ext.y \
modules/io/io.y \
modules/io/memory_stream.y \
modules/io/buffered_stream.y \
modules/fs/fs.y \
modules/fs/fs_windows.y \
modules/fs/file.y \
modules/fs/ops.y \
modules/fs/path.y \
modules/fs/path_windows.y \
modules/log/log.y \
modules/math/math.y \
modules/math/math_ext.y \
modules/os/env.y \
modules/os/env_windows.y \
modules/os/prog.y \
modules/os/prog_windows.y \
modules/testing/testing.y \
modules/time/time_ext.y \
modules/time/datetime.y \
modules/encoding/codec.y \
modules/encoding/util.y \
modules/encoding/json.y \
modules/encoding/yaml.y \
modules/encoding/xml.y \
modules/crypto/base64.y \
modules/strconv/int.y \
modules/strconv/float.y \
modules/strconv/bool.y \
modules/strconv/quote.y \
modules/fmt/fmt.y \
modules/bytes/bytes.y \
modules/unicode/unicode.y \
modules/crypto/crypto.y \
modules/crypto/crc.y \
modules/crypto/sha256.y \
modules/crypto/md5.y \
modules/crypto/tls.y \
modules/compress/rle.y \
modules/compress/util.y \
modules/compress/deflate.y \
modules/compress/gzip/gzip.y \
modules/compress/zip/zip.y \
modules/compress/tar/tar.y \
modules/compress/zstd/zstd.y \
modules/compress/xz/xz.y \
modules/html/html.y \
modules/image/image.y \
modules/net/net.y \
modules/net/net_stream.y \
modules/net/net_windows.y"

UPDATE=0
for arg in "$@"; do
    case "$arg" in
        --update) UPDATE=1 ;;
        --keep)   ;;
        *) echo "未知参数 $arg"; exit 2 ;;
    esac
done

# 平台判定：线程/网络相关示例只在 Windows 上进入回归（Linux 的线程库是不支持实现）
IS_WIN=0
case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) IS_WIN=1 ;;
esac

# 线程/同步/网络示例额外需要的模块
NETLIB="modules/thread/thread.y \
modules/thread/thread_windows.y \
modules/sync/sync.y \
modules/sync/sync_windows.y \
modules/net/net.y \
modules/net/net_stream.y \
modules/net/net_windows.y \
modules/net/tcp.y \
modules/net/udp.y \
modules/net/unix.y \
modules/net/http/http.y \
modules/net/http/client.y \
modules/net/http/server.y \
modules/net/mqtt/mqtt.y"

TMP=examples/build
EXPECT=examples/expect
mkdir -p "$TMP" "$EXPECT" "$TMP/tmp"

pass=0
fail=0
skip=0
failed_list=""

run_one() {
    local src="$1"
    local extra="${2:-}"
    local base
    base=$(basename "$src" .y)
    local exe="$TMP/$base.exe"
    local log="$TMP/$base.compile.log"
    local out="$TMP/$base.out"

    if ! $YI "$src" $LIB $extra -o "$exe" > "$log" 2>&1; then
        echo "COMPILE FAIL: $base"
        sed -n '1,8p' "$log" | sed 's/^/    /'
        fail=$((fail + 1))
        failed_list="$failed_list $base(compile)"
        return
    fi
    if ! "$exe" > "$out" 2> "$TMP/$base.err"; then
        echo "RUN FAIL: $base (退出码 $?)"
        sed -n '1,8p' "$TMP/$base.err" | sed 's/^/    /'
        fail=$((fail + 1))
        failed_list="$failed_list $base(run)"
        return
    fi

    local exp="$EXPECT/$base.expect"
    if [ "$UPDATE" = "1" ]; then
        cp "$out" "$exp"
        pass=$((pass + 1))
        echo "UPDATE: $base"
        return
    fi
    if [ ! -f "$exp" ]; then
        skip=$((skip + 1))
        echo "NO EXPECT: $base（用 --update 生成期望输出）"
        return
    fi
    if diff -u --strip-trailing-cr "$exp" "$out" > "$TMP/$base.diff" 2>&1; then
        pass=$((pass + 1))
        echo "PASS: $base"
    else
        echo "DIFF FAIL: $base"
        sed -n '1,12p' "$TMP/$base.diff" | sed 's/^/    /'
        fail=$((fail + 1))
        failed_list="$failed_list $base(diff)"
    fi
}

for group in basics stdlib apps; do
    for src in examples/$group/*.y; do
        [ -f "$src" ] || continue
        base=$(basename "$src" .y)
        # 与线程/网络相关的示例：只有 Windows 实现了线程库，因此在 Windows 上
        # 作为回归项编译运行，其它平台跳过（见 README「thread / sync / net」）。
        if [ "$base" = "51_thread_net" ] || [ "$base" = "56_net_stream" ] ||
           [ "$base" = "57_net_sockets" ] || [ "$base" = "58_http" ] || [ "$base" = "59_mqtt" ]; then
            if [ "$IS_WIN" = "1" ]; then
                run_one "$src" "$NETLIB"
            else
                echo "SKIP: $base（平台相关，单独测试）"
                skip=$((skip + 1))
            fi
            continue
        fi
        # 61_meta_reflect 依赖 @meta 元数据与运行期字段描述符（modules/reflect），
        # 该子系统已在「删除反射」的改动里整体移除，示例保留作语法参考但不再纳入回归。
        if [ "$base" = "61_meta_reflect" ]; then
            echo "SKIP: $base（反射子系统已移除，见 modules/runtime/type.y 说明）"
            skip=$((skip + 1))
            continue
        fi
        run_one "$src"
    done
done

echo ""
echo "通过 $pass，失败 $fail，跳过 $skip"
if [ "$fail" -ne 0 ]; then
    echo "失败项：$failed_list"
    exit 1
fi
echo "全部示例通过"
