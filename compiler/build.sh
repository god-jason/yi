#!/usr/bin/env bash
# ============================================================================
# compiler 构建脚本
#
#   bash compiler/build.sh
#
# 用现有编译器（bin/y.exe）编译 compiler 工程，产物是 bin/y2.exe。
# y2 目前支持：.y → 语义检查 → MIR → x86-64 机器码 → PE32+ 可执行文件。
# ============================================================================
set -e
cd "$(dirname "$0")" || exit 1

if [ ! -x ../bin/y.exe ]; then
    echo "缺少 ../bin/y.exe：请先在仓库根目录运行 bash build.sh" >&2
    exit 1
fi

../bin/y.exe build
echo "已生成 ../bin/y2.exe"
