#!/usr/bin/env bash
# ============================================================================
# YI 编译器自身性能基准（编译吞吐）
#
#   度量四个维度：
#     1) 冷启动与热缓存：小输入 vs 模块较多输入的缓存收益；
#     2) 前端吞吐：--emit=check 只跑词法/语法/语义；
#     3) 优化等级：-O0 / -O1 / -O2 / -O3 / -Os 对编译耗时的影响；
#     4) 自编译吞吐：用 yi 编译整份编译器源码（当前源码树全部 .y 文件）。
#
#   用法：bash benchmarks/compile.sh          （REPS 控制重复次数，默认 3）
#   输出：终端表格 + benchmarks/RESULTS_COMPILE.md
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1
ROOT=$(cd .. && pwd)
YI=${YI:-"$ROOT/bin/y.exe"}
[ -x "$YI" ] || YI="$ROOT/compiler/build/y.exe"
OUT=out/compile
REPS=${REPS:-3}

if [ ! -x "$YI" ]; then
    echo "缺少 $YI：请先构建编译器（bash build.sh）"
    exit 1
fi
mkdir -p "$OUT"

# 自编译输入：直接取当前 compiler/src 下的全部源文件（源码结构变化时无需改这里）
SELF_SRC=$(cd "$ROOT" && find compiler/src -name '*.y' | sort | tr '\n' ' ')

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

# 输入规模：命令参数里存在的源文件行数合计
# （y2 的直接编译模式不输出词法单元数，所以用"源行数"作为规模口径，同样可比）
source_lines() {
    local total=0
    local a
    for a in "$@"; do
        if [ -f "$ROOT/$a" ]; then
            total=$((total + $(wc -l < "$ROOT/$a")))
        fi
    done
    echo "$total"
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
    local lines
    lines=$(source_lines "$@")
    if [ -z "$lines" ]; then lines=0; fi
    local rate="-"
    if [ "$ms" -gt 0 ] && [ "$lines" -gt 0 ]; then
        rate=$(awk -v l="$lines" -v m="$ms" 'BEGIN{ printf "%.1f", l*1000/m/1000 }')
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$note" "$ms" "$lines" "$rate" >> "$ROWS_FILE"
    printf '   %-26s %6s ms   %8s 行  %8s 千行/秒\n' "$name" "$ms" "$lines" "$rate"
}

echo "== 环境 =="
echo "os: $(uname -srm)"
echo "yi: $("$YI" --version)"
echo "REPS=$REPS（每项取最小耗时）"
echo

# 预热缓存（模块库的 .yar）
( cd "$ROOT" && "$YI" examples/apps/32_wordcount.y -o "$OUT/warm.exe" ) > /dev/null 2>&1

echo "== 1) 冷启动 / 热缓存 =="
measure "hello 冷缓存"      "单文件 + --no-cache"       "$REPS" "$YI" examples/hello.y --no-cache -o "$OUT/hello.exe"
measure "hello 热缓存"      "单文件 + 复用 .yar"        "$REPS" "$YI" examples/hello.y -o "$OUT/hello.exe"
measure "wordcount 冷缓存"  "多模块导入 + --no-cache"  "$REPS" "$YI" examples/apps/32_wordcount.y --no-cache -o "$OUT/wc.exe"
measure "wordcount 热缓存"  "多模块导入 + 复用 .yar"   "$REPS" "$YI" examples/apps/32_wordcount.y -o "$OUT/wc.exe"

echo
echo "== 2) 前端 vs 全流程（自编译整份编译器源码）=="
measure "前端检查 --emit=check" "词法/语法/语义"        "$REPS" "$YI" $SELF_SRC --emit=check
measure "全流程 -O0"            "含代码生成 + 链接"     "$REPS" "$YI" $SELF_SRC -O0 -o "$OUT/self_O0.exe"

echo
echo "== 3) 优化等级（自编译全流程）=="
for o in 1 2 3; do
    measure "全流程 -O$o" "优化等级 -O$o" "$REPS" "$YI" $SELF_SRC "-O$o" -o "$OUT/self_O$o.exe"
done
measure "全流程 -Os" "体积优先" "$REPS" "$YI" $SELF_SRC -Os -o "$OUT/self_Os.exe"

# ---------------------------------------------------------------- 汇总表
table="| 场景 | 说明 | 耗时 (ms) | 源行数 | 千行/秒 |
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
    echo "- 自编译输入 = \`compiler/src\` 下全部 .y 文件（整份编译器）。"
    echo "- 千行/秒 = 源文件行数 ÷ 耗时，用于横向比较不同优化等级的前端+后端吞吐。"
} > RESULTS_COMPILE.md

echo
echo "已写入 RESULTS_COMPILE.md"
