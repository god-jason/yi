#!/usr/bin/env bash
# ============================================================================
# 构建 YI 编译器（自举链）—— 最终产物输出到 bin/
#
#   bash compiler/build.sh
#
# 链路：bootstrap/by.exe（stage-0，C 实现）→ compiler/build/y0 →
#       y1 → y2 → y3（不动点校验 cmp）→ bin/y.exe
#
# 说明：
#   * 最终可执行文件统一放 bin/（by.exe / y.exe / ydb.exe / ydbd.exe）；
#   * 中间产物与库缓存在 compiler/build/（y0..y3、cache/、tmp/）；
#   * bootstrap/by.exe 依赖 stage-0 运行时静态库 bootstrap/libyirt.a，
#     该库由 bootstrap/runtime/*.c 现场编译（xmake -P bootstrap，仓库不存二进制）；
#   * 运行时实现以 modules/runtime/*.y 为准（由 y.exe 编译进各目标程序）。
# ============================================================================
set -e
cd "$(dirname "$0")/.." || exit 1

BIN=bin
MID=compiler/build
mkdir -p "$BIN" "$MID"

SRC="compiler/main.y compiler/consts.y compiler/diag.y compiler/target.y compiler/mod.y compiler/cache.y compiler/opt.y compiler/lexer.y compiler/parser.y compiler/sema.y compiler/codegen.y compiler/platform.y compiler/backend.y compiler/backend_x64.y compiler/backend_x86.y compiler/backend_arm64.y compiler/backend_arm.y compiler/backend_riscv.y compiler/coff.y compiler/asm_x64.y compiler/asm_x86.y compiler/asm_arm64.y compiler/asm_arm.y compiler/asm_riscv.y compiler/pe.y compiler/elf.y"

if [ ! -x bootstrap/by.exe ]; then
    echo "缺少 bootstrap/by.exe（stage-0）：请先运行 bash build.sh 或 xmake -P bootstrap"
    exit 1
fi

./bootstrap/by.exe $SRC -o "$MID/y0.exe"
"$MID/y0.exe" $SRC --arc-off -o "$MID/y1.exe"
"$MID/y1.exe" $SRC --arc-off -o "$MID/y2.exe"
"$MID/y2.exe" $SRC --arc-off -o "$MID/y3.exe"
cmp "$MID/y2.exe" "$MID/y3.exe"
cp "$MID/y3.exe" "$BIN/y.exe"
echo "已生成 $BIN/y.exe（自举不动点校验通过）"
