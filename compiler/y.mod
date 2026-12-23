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
entry: src/driver/main.y
output: ../bin/y2.exe

modules:
  - runtime

# 源文件按"层"组织；构建顺序不影响语义（YI 的声明收集与实现分离）。
# 新增文件时在对应层下面追加，保持列表可读。
sources:
  # ---- 公共基础层 ----
  - src/common/source_file.y
  - src/common/diagnostic.y
  - src/common/string_pool.y
  - src/common/text_sink.y
  - src/common/hash_util.y
  # ---- 前端 ----
  - src/frontend/token.y
  - src/frontend/lexer.y
  - src/frontend/token_cursor.y
  - src/frontend/ast_node.y
  - src/frontend/ast_type_ref.y
  - src/frontend/ast_expr.y
  - src/frontend/ast_stmt.y
  - src/frontend/ast_decl.y
  - src/frontend/parser_type.y
  - src/frontend/parser_expr.y
  - src/frontend/parser_stmt.y
  - src/frontend/parser_decl.y
  - src/frontend/parser.y
  - src/frontend/ast_printer.y
  # ---- 语义层 ----
  - src/semantic/target_info.y
  - src/semantic/source_naming.y
  - src/semantic/type_info.y
  - src/semantic/class_info.y
  - src/semantic/symbol.y
  - src/semantic/scope.y
  - src/semantic/type_table.y
  - src/semantic/type_resolver.y
  - src/semantic/module_loader.y
  - src/semantic/semantic_context.y
  - src/semantic/declaration_collector.y
  - src/semantic/layout_planner.y
  - src/semantic/expression_checker.y
  - src/semantic/access_checker.y
  - src/semantic/statement_checker.y
  - src/semantic/semantic_analyzer.y
  # ---- 中端（MIR） ----
  - src/mir/mir_instr.y
  - src/mir/mir_builder.y
  # ---- 优化 ----
  - src/optimize/mir_pass.y
  - src/optimize/pass_fold.y
  - src/optimize/pass_cleanup.y
  # ---- 后端 ----
  - src/backend/byte_emitter.y
  - src/backend/x64_encoder.y
  - src/backend/arm_encoder.y
  - src/backend/x86_encoder.y
  - src/backend/import_table.y
  - src/backend/register_allocator.y
  - src/backend/asm_assembler.y
  - src/backend/mir_codegen.y
  - src/backend/x64_codegen.y
  - src/backend/x86_codegen.y
  - src/backend/coff32_writer.y
  - src/backend/arm64_encoder.y
  - src/backend/arm64_codegen.y
  - src/backend/arm_codegen.y
  - src/backend/riscv_encoder.y
  - src/backend/riscv_codegen.y
  # ---- 链接（目标文件写出） ----
  - src/linker/coff_writer.y
  - src/linker/pe_writer.y
  - src/linker/elf_object_writer.y
  - src/linker/elf_exec_writer.y
  # ---- 驱动 ----
  - src/driver/compiler_driver.y
  - src/driver/main.y
