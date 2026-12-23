# ============================================================================
# YI 语言编译器（y）工程说明
#
# 在 compiler/ 目录下直接运行 `build/y.exe` 即可构建（首次请用根目录 build.sh）：
#   入口 entry + sources（相对本文件所在目录），产物 output。
#
#   build/y.exe                 → 构建 bin/y.exe（自举编译器）
#   build/y.exe -v              → 显示单元/优化过程
#
# sources 项可以是文件，也可以是通配符：`*.y`（当前目录）、`**/*.y`（含子目录）、
# `src/*.y`（指定目录）。这里按依赖顺序显式列出，想省事可换成 `- "*.y"`。
# ============================================================================
name: y
version: 1.0.0
description: YI 语言编译器（自举实现，自带 x86-64 汇编器与 PE/ELF 链接器）
arch: x64
platform: windows
entry: main.y
output: ../bin/y.exe

modules:
  - runtime

sources:
  - main.y
  - diag.y
  - target.y
  - mod.y
  - cache.y
  - opt.y
  - lexer.y
  - parser.y
  - sema.y
  - codegen.y
  - platform.y
  - backend.y
  - backend_x64.y
  - backend_x86.y
  - backend_arm64.y
  - backend_arm.y
  - backend_riscv.y
  - coff.y
  - asm_x64.y
  - asm_x86.y
  - asm_arm64.y
  - asm_arm.y
  - asm_riscv.y
  - pe.y
  - elf.y
