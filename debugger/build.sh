#!/usr/bin/env bash
# ============================================================================
# 构建 YI 调试器
#
#   bash debugger/build.sh             # 本机平台 → build/ydb(.exe) + build/ydbd(.exe)
#   bash debugger/build.sh linux       # 交叉编译 Linux 版 → build/ydb-linux + build/ydbd-linux
#   bash debugger/build.sh windows     # 显式构建 Windows 版
#
# ydb  调试器前端：ydb [--remote host:port] 目标 [参数...]
# ydbd 远程调试服务：ydbd <端口>   （IDE 通过 TCP 文本协议驱动调试）
# ============================================================================
set -u
cd "$(dirname "$0")/.." || exit 1

YI=./build/y.exe
if [ ! -x "$YI" ]; then
    YI=./build/yi.exe
fi
if [ ! -x "$YI" ]; then
    echo "缺少 build/y.exe：请先构建编译器（bash build/boot.sh）"
    exit 1
fi

COMMON="debugger/dbg_sym.y debugger/dbg_backend.y debugger/dbg_remote.y"

build_for() {
    local os="$1" backend="$2" netf="$3" suffix="$4" target="$5"
    local tin=""
    if [ -n "$target" ]; then
        tin="--target $target"
    fi
    $YI $tin debugger/yidbg.y $COMMON "$backend" modules/net/net.y "$netf" \
        -o "build/ydb$suffix" || return 1
    $YI $tin debugger/yidbgd.y $COMMON "$backend" modules/net/net.y "$netf" \
        -o "build/ydbd$suffix" || return 1
    echo "已生成 build/ydb$suffix / build/ydbd$suffix（$os）"
}

case "${1:-host}" in
    linux)
        build_for "linux" debugger/dbg_local_linux.y modules/net/net_linux.y \
                  "-linux" "x86_64-linux-gnu"
        ;;
    windows)
        build_for "windows" debugger/dbg_local_windows.y modules/net/net_windows.y \
                  ".exe" "x86_64-windows-gnu"
        ;;
    *)
        case "$(uname -s 2>/dev/null)" in
            Linux*)
                build_for "linux" debugger/dbg_local_linux.y \
                          modules/net/net_linux.y "" ""
                ;;
            *)
                build_for "windows" debugger/dbg_local_windows.y \
                          modules/net/net_windows.y ".exe" ""
                ;;
        esac
        ;;
esac
