#!/usr/bin/env bash
# ============================================================================
# YI 全局构建脚本
#
#   bash build.sh              # 构建全部：stage-0 + 编译器 + 调试器
#   bash build.sh compiler     # 只构建编译器（跳过调试器）
#   bash build.sh linux        # 额外交叉编译 Linux 版调试器
#
# 产物统一在 bin/：
#   bin/by.exe    stage-0 初代编译器（C 实现，运行时由 bootstrap/runtime 源码构建）
#   bin/y.exe     YI 正式编译器（自举，编译器自身也是 YI 程序，源码在 old/）
#   bin/y2.exe    YI 新一代编译器（分层 MIR + 多目标后端，源码在 compiler/）
#   bin/ydb.exe   调试器前端（本地调试 / 远程调试客户端）
#   bin/ydbd.exe  远程调试服务（IDE 通过 TCP 文本协议驱动调试）
#
# 仓库不携带预编译运行时库：bootstrap/libyirt.a 由 bootstrap/runtime/*.c
# 现场编译（xmake target yirt，或 build.sh 里的 gcc 备用流程）。
# 中间产物与缓存在 old/build/（y0..y3、cache/、tmp/）与 compiler/build/。
# ============================================================================
set -e
cd "$(dirname "$0")" || exit 1

BIN=bin
mkdir -p "$BIN"

list_artifacts() {
    echo ""
    echo "=== 产物清单（$BIN/） ==="
    local suf=""
    if [ -f "$BIN/by.exe" ]; then
        suf=".exe"
    fi
    local n
    for n in by y ydb ydbd; do
        local f="$BIN/$n$suf"
        if [ -f "$f" ]; then
            printf "  %-22s %s 字节
" "$n$suf" "$(wc -c < "$f" | tr -d ' ')"
        fi
    done
    for n in ydb-linux ydbd-linux; do
        local f="$BIN/$n"
        if [ -f "$f" ]; then
            printf "  %-22s %s 字节
" "$n" "$(wc -c < "$f" | tr -d ' ')"
        fi
    done
}

echo "=== [1/3] stage-0（bootstrap/by.exe）→ $BIN ==="
if [ ! -x bootstrap/by.exe ] || [ ! -f bootstrap/libyirt.a ]; then
    echo "缺少 bootstrap/by.exe 或 libyirt.a：从源码构建 stage-0（bootstrap/runtime + bootstrap/src）"
    if command -v xmake >/dev/null 2>&1; then
        xmake -P bootstrap
    else
        # 没有 xmake 时用 gcc 直接构建（等价于 xmake.lua 的 release 配置；
        # YI_VERSION 在 driver.c 里有默认值，无需额外定义）
        (
            cd bootstrap || exit 1
            mkdir -p build/obj
            CFLAGS="-O2 -std=c11 -D_CRT_SECURE_NO_WARNINGS"
            gcc $CFLAGS -Iruntime -c runtime/yi_rt.c -o build/obj/yi_rt.o || exit 1
            gcc $CFLAGS -Iruntime -c runtime/yi_jump.c -o build/obj/yi_jump.o || exit 1
            ar rcs libyirt.a build/obj/yi_rt.o build/obj/yi_jump.o || exit 1
            gcc $CFLAGS -Isrc -Iruntime src/*.c -L. -lyirt -o by.exe || exit 1
        ) || { echo "stage-0 构建失败"; exit 1; }
    fi
fi
cp bootstrap/by.exe "$BIN/by.exe"
echo "已生成 $BIN/by.exe"

echo "=== [2/3] 编译器自举 → $BIN/y.exe（old/，v1）→ $BIN/y2.exe（compiler/，新一代） ==="
bash old/build.sh
bash compiler/build.sh

if [ "${1:-all}" = "compiler" ]; then
    echo ""
    echo "已完成（跳过调试器）。"
    list_artifacts
    exit 0
fi

echo "=== [3/3] 调试器 → $BIN/ydb(.exe)、ydbd(.exe) ==="
case "${1:-all}" in
    linux)
        bash debugger/build.sh linux
        ;;
    *)
        bash debugger/build.sh
        ;;
esac

echo ""
echo "=== 构建完成 ==="
list_artifacts
