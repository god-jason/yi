# ============================================================================
# YI 调试器（ydb）工程说明
#
#   cd debugger && ../../bin/y.exe                → 构建 ../bin/ydb.exe
#   cd debugger && ../../bin/y.exe --remote 127.0.0.1:9000 ../prog.exe
#
# 远程调试服务（ydbd）请用 bash debugger/build.sh 构建（入口 yidbgd.y）。
#
# 平台相关后端按文件后缀自动选择：
#   dbg_local_windows.y  → Windows（Win32 调试 API）
#   dbg_local_linux.y    → Linux（ptrace）
# ============================================================================
name: ydb
version: 1.0.0
description: YI 调试器前端（本地调试 + 经 ydbd 的远程调试）
arch: x64
platform: windows
entry: yidbg.y
output: ../bin/ydb.exe

sources:
  - yidbg.y
  - dbg_sym.y
  - dbg_backend.y
  - dbg_remote.y
  - dbg_local_windows.y
  - ../modules/io/stream.y
  - ../modules/io/buffered_stream.y
  - ../modules/net/net.y
  - ../modules/net/net_stream.y
  - ../modules/net/net_windows.y
