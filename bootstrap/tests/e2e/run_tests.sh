#!/usr/bin/env bash
# YI 端到端测试：编译 tests/e2e/*.y 并与 .expect 比对输出
set -u
cd "$(dirname "$0")/../.." || exit 1

AC=./by.exe
[ -x "$AC" ] || { echo "by.exe 未构建（见 README 的 stage-0 构建说明）"; exit 1; }

TMP=tests/e2e/build
mkdir -p "$TMP"
pass=0
fail=0
failed_list=""

for src in tests/e2e/*.y; do
    base=$(basename "$src" .y)
    exp="tests/e2e/$base.expect"
    out="$TMP/$base.out"
    exe="$TMP/$base.exe"

    if ! "$AC" "$src" -o "$exe" > "$TMP/$base.compile.log" 2>&1; then
        echo "COMPILE FAIL: $base"
        sed -n '1,12p' "$TMP/$base.compile.log" | sed 's/^/    /'
        fail=$((fail + 1))
        failed_list="$failed_list $base(compile)"
        continue
    fi

    if ! "$exe" > "$out" 2> "$TMP/$base.err"; then
        echo "RUNTIME FAIL: $base (exit $?)"
        sed -n '1,12p' "$TMP/$base.err" | sed 's/^/    /'
        fail=$((fail + 1))
        failed_list="$failed_list $base(run)"
        continue
    fi

    if diff -u --strip-trailing-cr "$exp" "$out" > "$TMP/$base.diff" 2>&1; then
        pass=$((pass + 1))
        echo "PASS: $base"
    else
        echo "DIFF FAIL: $base"
        sed -n '1,20p' "$TMP/$base.diff" | sed 's/^/    /'
        fail=$((fail + 1))
        failed_list="$failed_list $base(diff)"
    fi
done

echo "-----------------------------------------"
echo "端到端：通过 $pass，失败 $fail"
[ -n "$failed_list" ] && echo "失败用例:$failed_list"
[ "$fail" -eq 0 ]
