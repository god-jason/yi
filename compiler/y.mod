# ============================================================================
# compiler —— YI 语言第二代编译器（分层重构版）
#
# 设计目标：
#   * 分层：驱动 / 前端 / 语义 / MIR / 优化 / 后端 / 目标文件 / 链接，各层只依赖下层接口
#   * 分阶段：.y --前端--> .mir --后端--> .s --汇编--> .o --链接--> 可执行文件
#     每个阶段都能独立执行，因此可以按单元并行（类似 make -j）
#   * 低内存：不生成"整份汇编文本"的大 Vector<string>，中间结果落临时文件，
#     机器指令直接编码成字节缓冲
#
# 命名规范（全工程统一，便于一眼分辨符号种类）：
#   * 接口 / 类        大驼峰 PascalCase      例：SourceFile、MirFunction
#   * 类字段 / 类方法  小驼峰 camelCase       例：lineStarts、scanAll()
#   * 结构体字段       下划线 snake_case      例：file_path、block_id
#   * 局部变量 / 参数  下划线 snake_case      例：token_count、source_path
#   * 顶层函数         下划线 snake_case      例：read_source_file()
#   * 常量             全大写                 例：MAX_BUFFER_BYTES
#   * 枚举成员         PascalCase 带类型前缀  例：TtIdentifier
# ============================================================================
name: y2
version: 0.1.0
description: YI 语言第二代编译器（分层、可并行、多目标）
arch: x64
platform: windows
entry: main.y
output: ../bin/y2.exe

modules:
  - runtime

# 子目录隔离：每个目录是一个独立子模块（common/frontend/semantic/mir/
# optimize/backend/...），跨模块引用必须 import 且被引用符号必须 export。
isolate: subdirs

# 源文件按"层"组织；构建顺序不影响语义（YI 的声明收集与实现分离）。
# 新增文件时在对应层下面追加，保持列表可读。
sources:
  # ---- 公共基础层 ----
  - common/source_file.y
  - common/diagnostic.y
  - common/string_pool.y
  - common/text_sink.y
  - common/hash_util.y
  # ---- 前端 ----
  - frontend/token.y
  - frontend/lexer.y
  - frontend/token_cursor.y
  - frontend/ast_node.y
  - frontend/ast_type_ref.y
  - frontend/ast_expr.y
  - frontend/ast_stmt.y
  - frontend/ast_decl.y
  - frontend/parser_type.y
  - frontend/parser_expr.y
  - frontend/parser_stmt.y
  - frontend/parser_decl.y
  - frontend/parser.y
  - frontend/ast_printer.y
  # ---- 语义层 ----
  - semantic/target_info.y
  - semantic/source_naming.y
  - semantic/type_info.y
  - semantic/class_info.y
  - semantic/symbol.y
  - semantic/scope.y
  - semantic/type_table.y
  - semantic/type_resolver.y
  - semantic/module_loader.y
  - semantic/semantic_context.y
  - semantic/declaration_collector.y
  - semantic/layout_planner.y
  - semantic/expression_checker.y
  - semantic/access_checker.y
  - semantic/statement_checker.y
  - semantic/semantic_analyzer.y
  # ---- 中端（MIR） ----
  - mir/mir_instr.y
  - mir/mir_text.y
  - mir/mir_builder.y
  # ---- 优化 ----
  - optimize/mir_pass.y
  - optimize/pass_fold.y
  - optimize/pass_cleanup.y
  # ---- 后端：公共设施 ----
  - backend/byte_emitter.y
  - backend/register_allocator.y
  - backend/mir_codegen.y
  # ---- 后端：x86（x86 / x64，Intel 风格汇编 + SIMD） ----
  - backend/x86/x64_encoder.y
  - backend/x86/x86_encoder.y
  - backend/x86/import_table.y
  - backend/x86/x64_codegen.y
  - backend/x86/x86_codegen.y
  - backend/x86/coff32_writer.y
  - backend/x86/asm_assembler.y
  - backend/x86/asm_x86_simd.y
  # ---- 后端：arm（A32 / Thumb-2 / Thumb-1 / AArch64） ----
  - backend/arm/arm_encoder.y
  - backend/arm/thumb2_encoder.y
  - backend/arm/thumb1_encoder.y
  - backend/arm/arm64_encoder.y
  - backend/arm/arm_codegen.y
  - backend/arm/arm64_codegen.y
  - backend/arm/asm_arm.y
  - backend/arm/asm_thumb.y
  - backend/arm/asm_thumb1.y
  - backend/arm/asm_arm64.y
  # ---- 后端：riscv（RV64IM + A） ----
  - backend/riscv/riscv_encoder.y
  - backend/riscv/riscv_codegen.y
  - backend/riscv/asm_riscv.y
  # ---- 后端：mips（mips32 r2 / mips64 r2，小端） ----
  - backend/mips/mips_encoder.y
  - backend/mips/mips_codegen.y
  - backend/mips/asm_mips.y
  # ---- 后端：loongarch（LA64） ----
  - backend/loongarch/la64_encoder.y
  - backend/loongarch/la64_codegen.y
  - backend/loongarch/asm_loongarch.y
  # ---- 链接（目标文件写出） ----
  - linker/coff_writer.y
  - linker/coff_linker.y
  - linker/pe_writer.y
  - linker/elf_object_writer.y
  - linker/elf_exec_writer.y
  # ---- 驱动 ----
  - driver/compiler_driver.y
  - driver/ylib_bundle.y
  - main.y
