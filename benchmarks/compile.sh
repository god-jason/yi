#!/usr/bin/env bash
# ============================================================================
# YI 编译器自身性能基准（编译吞吐）
#
#   度量四个维度：
#     1) 冷启动与热缓存：小输入 vs 模块较多输入的缓存收益；
#     2) 前端吞吐：--emit=check 只跑词法/语法/语义；
#     3) 优化等级：-O0 / -O1 / -O2 / -O3 / -Os 对编译耗时的影响；
#     4) 自编译吞吐：用 yi 编译整份编译器源码（37 文件、约 13 万词法单元）。
#
#   用法：bash benchmarks/compile.sh          （REPS 控制重复次数，默认 3）
#   输出：终端表格 + benchmarks/RESULTS_COMPILE.md
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1
ROOT=$(cd .. && pwd)
YI="$ROOT/bin/y.exe"
[ -x "$YI" ] || YI="$ROOT/compiler/build/y.exe"
OUT=out/compile
REPS=${REPS:-3}

if [ ! -x "$YI" ]; then
    echo "缺少 $YI：请先构建编译器（bash build.sh）"
    exit 1
fi
mkdir -p "$OUT"

SELF_SRC="compiler/main.y compiler/diag.y compiler/target.y compiler/mod.y \
compiler/cache.y compiler/opt.y compiler/lexer.y compiler/parser.y \
compiler/sema.y compiler/codegen.y compiler/platform.y compiler/backend.y \
compiler/backend_x64.y compiler/backend_x86.y compiler/backend_arm64.y \
compiler/backend_arm.y compiler/backend_riscv.y compiler/coff.y \
compiler/asm_x64.y compiler/asm_x86.y compiler/asm_arm64.y compiler/asm_arm.y \
compiler/asm_riscv.y compiler/pe.y compiler/elf.y"

# 模块较多的输入（覆盖 modules/ 下多个库文件）
LIBS="modules/core/array_ext.y modules/core/string_ext.y modules/fs/ops.y \
modules/io/io.y modules/fs/fs.y modules/fs/fs_windows.y modules/fs/file.y \
modules/fs/path.y modules/fs/path_windows.y modules/log/log.y \
modules/math/math_ext.y modules/os/env.y modules/os/env_windows.y modules/os/prog.y modules/os/prog_windows.y \
modules/testing/testing.y modules/time/time_ext.y modules/time/datetime.y \
modules/encoding/codec.y modules/encoding/util.y modules/encoding/json.y modules/encoding/yaml.y \
modules/crypto/base64.y"

now_ns() { date +%s%N; }

# 计时：$1=重复次数，其余为命令；输出最小毫秒数（失败输出 -1）
best_ms() {
    local reps=$1
    shift
    local best=-1
    local k=0 s e ms
    while [ "$k" -lt "$reps" ]; do
        s=$(now_ns)
        if ! ( cd "$ROOT" && "$@" ) > "$OUT/last.log" 2>&1; then
            echo -1
            return
        fi
        e=$(now_ns)
        ms=$(( (e - s) / 1000000 ))
        if [ "$best" -lt 0 ] || [ "$ms" -lt "$best" ]; then
            best=$ms
        fi
        k=$((k + 1))
    done
    echo "$best"
}

tokens_of_log() {
    awk -F'，' '/词法单元/{ gsub(/[^0-9]/, "", $2); print $2; exit }' "$OUT/last.log"
}

ROWS_FILE="$OUT/rows.txt"
: > "$ROWS_FILE"

# $1=场景名 $2=说明 $3=reps $4...=命令
measure() {
    local name=$1
    local note=$2
    local reps=$3
    shift 3
    local ms
    ms=$(best_ms "$reps" "$@")
    local tok
    tok=$(tokens_of_log)
    if [ -z "$tok" ]; then tok=0; fi
    local rate="-"
    if [ "$ms" -gt 0 ] && [ "$tok" -gt 0 ]; then
        rate=$(awk -v t="$tok" -v m="$ms" 'BEGIN{ printf "%.1f", t*1000/m/10000 }')
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$note" "$ms" "$tok" "$rate" >> "$ROWS_FILE"
    printf '   %-26s %6s ms   %8s 词法单元  %8s 万词法/秒\n' "$name" "$ms" "$tok" "$rate"
}

echo "== 环境 =="
echo "os: $(uname -srm)"
echo "yi: $("$YI" --version)"
echo "REPS=$REPS（每项取最小耗时）"
echo

# 预热缓存（模块库的 .yar）
( cd "$ROOT" && "$YI" examples/apps/32_wordcount.y $LIBS -o "$OUT/warm.exe" ) > /dev/null 2>&1

echo "== 1) 冷启动 / 热缓存 =="
measure "hello 冷缓存"      "单文件 + --no-cache"       "$REPS" "$YI" examples/hello.y --no-cache -o "$OUT/hello.exe"
measure "hello 热缓存"      "单文件 + 复用 .yar"        "$REPS" "$YI" examples/hello.y -o "$OUT/hello.exe"
measure "wordcount 冷缓存"  "13 个模块库 + --no-cache"  "$REPS" "$YI" examples/apps/32_wordcount.y $LIBS --no-cache -o "$OUT/wc.exe"
measure "wordcount 热缓存"  "13 个模块库 + 复用 .yar"   "$REPS" "$YI" examples/apps/32_wordcount.y $LIBS -o "$OUT/wc.exe"

echo
echo "== 2) 前端 vs 全流程（自编译 37 文件）=="
measure "前端检查 --emit=check" "词法/语法/语义"        "$REPS" "$YI" $SELF_SRC --emit=check
measure "全流程 -O0"            "含代码生成 + 链接"     "$REPS" "$YI" $SELF_SRC -O0 -o "$OUT/self_O0.exe"

echo
echo "== 3) 优化等级（自编译全流程）=="
for o in 1 2 3; do
    measure "全流程 -O$o" "优化等级 -O$o" "$REPS" "$YI" $SELF_SRC "-O$o" -o "$OUT/self_O$o.exe"
done
measure "全流程 -Os" "体积优先" "$REPS" "$YI" $SELF_SRC -Os -o "$OUT/self_Os.exe"

# ---------------------------------------------------------------- 汇总表
table="| 场景 | 说明 | 耗时 (ms) | 词法单元 | 万词法/秒 |
| --- | --- | ---: | ---: | ---: |"
while IFS=$'\t' read -r name note ms tok rate; do
    table="$table
| $name | $note | $ms | $tok | $rate |"
done < "$ROWS_FILE"

echo
echo "== 汇总 =="
echo "$table"

{
    echo "# 编译器性能基准（自动生成）"
    echo
    echo "运行时间：$(date '+%Y-%m-%d %H:%M:%S')"
    echo
    echo "## 环境"
    echo
    echo "- OS：$(uname -srm)"
    echo "- yi：$("$YI" --version)"
    echo "- REPS=$REPS（每项热身/重复后取最小耗时）"
    echo
    echo "## 编译耗时"
    echo
    echo "$table"
    echo
    echo "说明："
    echo
    echo "- 冷缓存 = \`--no-cache\`（runtime 与 modules 全部重新编译）；热缓存 = 复用 \`build/cache\` 下的 \`.yar\`。"
    echo "- 前端检查 = \`--emit=check\`，只跑词法/语法/语义，不含代码生成与链接。"
    echo "- 自编译输入 = \`compiler/\` 下 25 个源文件（整份编译器，约 13 万词法单元）。"
    echo "- 万词法/秒 = 词法单元数 ÷ 耗时，用于横向比较不同优化等级的前端+后端吞吐。"
} > RESULTS_COMPILE.md

echo
echo "已写入 RESULTS_COMPILE.md"
