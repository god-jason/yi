#!/usr/bin/env bash
# ============================================================================
# 构建 YI 编译器（自举链）—— 最终产物输出到 bin/
#
#   bash old/build.sh
#
# 链路：bootstrap/by.exe（stage-0，C 实现）→ old/build/y0 →
#       y1 → y2 → y3（不动点校验 cmp）→ bin/y.exe
#
# 说明：
#   * 最终可执行文件统一放 bin/（by.exe / y.exe / ydb.exe / ydbd.exe）；
#   * 中间产物与库缓存在 old/build/（y0..y3、cache/、tmp/）；
#   * bootstrap/by.exe 依赖 stage-0 运行时静态库 bootstrap/libyirt.a，
#     该库由 bootstrap/runtime/*.c 现场编译（xmake -P bootstrap，仓库不存二进制）；
#   * 运行时实现以 modules/runtime/*.y 为准（由 y.exe 编译进各目标程序）。
# ============================================================================
set -e
cd "$(dirname "$0")/.." || exit 1

BIN=bin
MID=old/build
mkdir -p "$BIN" "$MID"

SRC="old/main.y old/consts.y old/diag.y old/target.y old/mod.y old/cache.y old/opt.y old/lexer.y old/parser.y old/sema.y old/codegen.y old/platform.y old/backend.y old/backend_x64.y old/backend_x86.y old/backend_arm64.y old/backend_arm.y old/backend_riscv.y old/coff.y old/asm_x64.y old/asm_x86.y old/asm_arm64.y old/asm_arm.y old/asm_riscv.y old/pe.y old/elf.y"

if [ ! -x bootstrap/by.exe ]; then
    echo "缺少 bootstrap/by.exe（stage-0）：请先运行 bash build.sh 或 xmake -P bootstrap"
    exit 1
fi

./bootstrap/by.exe $SRC -o "$MID/y0.exe"
"$MID/y0.exe" $SRC -o "$MID/y1.exe"
"$MID/y1.exe" $SRC -o "$MID/y2.exe"
"$MID/y2.exe" $SRC -o "$MID/y3.exe"
cmp "$MID/y2.exe" "$MID/y3.exe"
cp "$MID/y3.exe" "$BIN/y.exe"
echo "已生成 $BIN/y.exe（自举不动点校验通过）"
