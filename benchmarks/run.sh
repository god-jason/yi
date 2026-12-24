#!/usr/bin/env bash
# ============================================================================
# YI / C / Go 典型性能对比
#
#   用法：bash benchmarks/run.sh
#   环境变量：REPS（重复次数，默认 3）、SCALE（规模倍数，默认 1）、
#             BENCHES（默认 "loop fib array map string sort matrix obj float bytes sieve hashstr"）
#
#   输出：终端对比表 + benchmarks/RESULTS.md
# ============================================================================
set -u
cd "$(dirname "$0")" || exit 1
ROOT=$(cd .. && pwd)
YI=${YI:-"$ROOT/bin/y.exe"}
[ -x "$YI" ] || YI="$ROOT/compiler/build/y.exe"
OUT=out
REPS=${REPS:-3}
SCALE=${SCALE:-1}
BENCHES=${BENCHES:-"loop fib array map string sort matrix obj float bytes sieve hashstr"}

mkdir -p "$OUT"

now_ns() { date +%s%N; }

size_of() {
    case "$1" in
        loop)    echo $((80000000 * SCALE)) ;;
        fib)     echo $((36 + (SCALE - 1))) ;;
        array)   echo $((12000000 * SCALE)) ;;
        map)     echo $((1500000 * SCALE)) ;;
        string)  echo $((1200000 * SCALE)) ;;
        sort)    echo $((1200000 * SCALE)) ;;
        matrix)  echo $((450 * SCALE)) ;;
        obj)     echo $((8000000 * SCALE)) ;;
        float)   echo $((20000000 * SCALE)) ;;
        bytes)   echo $((28000000 * SCALE)) ;;
        sieve)   echo $((20000000 * SCALE)) ;;
        hashstr) echo $((800000 * SCALE)) ;;
        *)       echo 1 ;;
    esac
}

# ---------------------------------------------------------------- 工具链检查
GCC_OK=1
GO_OK=1
YI_OK=1
command -v gcc >/dev/null 2>&1 || GCC_OK=0
command -v go >/dev/null 2>&1 || GO_OK=0
[ -x "$YI" ] || YI_OK=0

echo "== 环境 =="
echo "os:   $(uname -srm)"
if [ $GCC_OK -eq 1 ]; then echo "gcc:  $(gcc --version | head -1)"; fi
if [ $GO_OK -eq 1 ]; then echo "go:   $(go version)"; fi
if [ $YI_OK -eq 1 ]; then echo "yi:   $("$YI" --version)"; fi
echo "SCALE=$SCALE  REPS=$REPS"
echo

declare -A BUILD_MS
declare -A MS
declare -A CHK

LANGS=""
[ $GCC_OK -eq 1 ] && LANGS="$LANGS c"
[ $GO_OK -eq 1 ] && LANGS="$LANGS go"
[ $YI_OK -eq 1 ] && LANGS="$LANGS yi"

# ---------------------------------------------------------------- 编译
build_lang() { # $1=lang $2=bench
    local lang=$1
    local b=$2
    local exe="$OUT/${b}_${lang}.exe"
    local log="$OUT/${b}_${lang}.log"
    local t0 t1
    t0=$(now_ns)
    case "$lang" in
        c)  gcc -O2 -o "$exe" "src/$b.c" >"$log" 2>&1 || return 1 ;;
        go) go build -o "$exe" "src/$b.go" >"$log" 2>&1 || return 1 ;;
        yi)
            # yi 需要相对仓库根目录的运行时路径（自动并入 modules/runtime/）
            ( cd "$ROOT" && "$YI" "benchmarks/src/$b.y" \
                -o "benchmarks/$OUT/${b}_yi.exe" ) >"$log" 2>&1 || return 1
            ;;
        *)  return 1 ;;
    esac
    t1=$(now_ns)
    BUILD_MS["${b}_${lang}"]=$(( (t1 - t0) / 1000000 ))
    return 0
}

# ---------------------------------------------------------------- 运行（外部计时）
run_lang() { # $1=lang $2=bench $3=n
    local lang=$1
    local b=$2
    local n=$3
    local exe="$OUT/${b}_${lang}.exe"
    local outfile="$OUT/${b}_${lang}.run.txt"
    local best=-1
    local s e ms k

    "$exe" "$n" >"$outfile" 2>&1   # 热身一次（不计时）
    k=0
    while [ "$k" -lt "$REPS" ]; do
        s=$(now_ns)
        "$exe" "$n" >"$outfile" 2>&1
        e=$(now_ns)
        ms=$(( (e - s) / 1000000 ))
        if [ "$best" -lt 0 ] || [ "$ms" -lt "$best" ]; then
            best=$ms
        fi
        k=$((k + 1))
    done
    CHK["${b}_${lang}"]=$(awk '/^RESULT/{print $2; exit}' "$outfile")
    MS["${b}_${lang}"]=$best
}

ROWS=""
for b in $BENCHES; do
    n=$(size_of "$b")
    echo "== ${b}（N=${n}）"
    for lang in $LANGS; do
        if ! build_lang "$lang" "$b"; then
            echo "   $lang: 编译失败（见 $OUT/${b}_${lang}.log）"
            MS["${b}_${lang}"]=-1
            CHK["${b}_${lang}"]="编译失败"
            continue
        fi
        run_lang "$lang" "$b" "$n"
        echo "   $lang: $((MS[${b}_${lang}])) ms，校验值 ${CHK[${b}_${lang}]:-?}，构建 $((BUILD_MS[${b}_${lang}])) ms"
    done
    ROWS="$ROWS $b"
done

# ---------------------------------------------------------------- 格式化辅助
fmt_s() { # ms -> 秒（3 位小数）
    if [ "${1:--1}" -lt 0 ] 2>/dev/null; then
        echo "-"
    else
        awk -v v="$1" 'BEGIN{ printf "%.3f", v/1000 }'
    fi
}

baseline() { # 返回 C 的毫秒数（不可用则空）
    local b=$1
    local v=${MS[${b}_c]:--1}
    if [ "$v" -lt 0 ]; then echo ""; else echo "$v"; fi
}

ratio() { # $1=ms $2=base
    local a=$1
    local c=$2
    if [ -z "$c" ] || [ "$a" -lt 0 ]; then
        echo "-"
    else
        awk -v a="$a" -v c="$c" 'BEGIN{ printf "%.1fx", a/c }'
    fi
}

# ---------------------------------------------------------------- 运行耗时表
hdr="| 基准 | N |"
sep="| --- | ---: |"
for lang in $LANGS; do
    case "$lang" in
        c)  hdr="$hdr C (s) | 倍率 |";      sep="$sep ---: | ---: |" ;;
        go) hdr="$hdr Go (s) | 倍率 |";     sep="$sep ---: | ---: |" ;;
        yi) hdr="$hdr YI (s) | 倍率 |";     sep="$sep ---: | ---: |" ;;
    esac
done
table="$hdr
$sep
"
for b in $ROWS; do
    n=$(size_of "$b")
    base=$(baseline "$b")
    line="| $b | $n |"
    for lang in $LANGS; do
        ms=${MS[${b}_${lang}]:--1}
        line="$line $(fmt_s "$ms") | $(ratio "$ms" "$base") |"
    done
    table="$table$line
"
done

echo "== 运行耗时（秒，取 $REPS 次最小值）=="
echo "$table"

# ---------------------------------------------------------------- 构建耗时表
btable="| 基准 |"
bsep="| --- |"
for lang in $LANGS; do
    btable="$btable ${lang} (ms) |"
    bsep="$bsep ---: |"
done
btable="$btable
$bsep"
for b in $ROWS; do
    bline="| $b |"
    for lang in $LANGS; do
        v=${BUILD_MS[${b}_${lang}]:--1}
        if [ "$v" -lt 0 ]; then v="-"; fi
        bline="$bline $v |"
    done
    btable="$btable
$bline"
done

echo "== 构建耗时（毫秒）=="
echo "$btable"
echo

# ---------------------------------------------------------------- 校验值
checks=""
allok=1
for b in $ROWS; do
    vals=""
    ref=""
    ok=1
    for lang in $LANGS; do
        v=${CHK[${b}_${lang}]:-?}
        vals="$vals $lang=$v"
        if [ "$lang" = "c" ] && [ "$v" != "?" ]; then
            ref=$v
        fi
    done
    for lang in $LANGS; do
        v=${CHK[${b}_${lang}]:-?}
        if [ -n "$ref" ] && [ "$v" != "$ref" ]; then
            ok=0
            allok=0
        fi
    done
    if [ $ok -eq 1 ]; then
        checks="$checks- $b：一致（$vals ）\n"
    else
        checks="$checks- $b：**不一致**（$vals ）\n"
    fi
done

printf '%b\n' "== 校验值 =="
printf '%b' "$checks"
echo
if [ $allok -eq 1 ]; then
    echo "三种语言结果一致。"
else
    echo "注意：存在校验值不一致，请检查算法或实现。"
fi

# ---------------------------------------------------------------- RESULTS.md
{
    echo "# 基准结果（自动生成）"
    echo
    echo "运行时间：$(date '+%Y-%m-%d %H:%M:%S')"
    echo
    echo "## 环境"
    echo
    echo "- OS：$(uname -srm)"
    if [ $GCC_OK -eq 1 ]; then echo "- gcc：$(gcc --version | head -1)"; fi
    if [ $GO_OK -eq 1 ]; then echo "- go：$(go version)"; fi
    if [ $YI_OK -eq 1 ]; then echo "- yi：$("$YI" --version)（自举编译器，默认 -O2 优化器）"; fi
    echo "- SCALE=$SCALE，REPS=$REPS（每项热身 1 次，取最小值）"
    echo
    echo "## 运行耗时"
    echo
    echo "$table"
    echo "倍率为相对 C 的倍数（越大越慢）。"
    echo
    echo "## 构建耗时"
    echo
    echo "$btable"
    echo
    echo "## 校验值"
    echo
    printf '%b' "$checks"
    echo
    echo "> 校验值用于确认三种语言执行同一算法、结果未被优化器消除。"
} > RESULTS.md

echo
echo "已写入 RESULTS.md"
