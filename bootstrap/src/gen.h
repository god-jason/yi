/*
 * AST → YIR 代码生成
 * 约定：
 *   - 标量值占一个虚拟寄存器（8 字节）
 *   - 聚合值（Struct / 固定数组 / any）以“地址”形式表示，虚拟寄存器保存指针
 *   - 局部变量通过 alloca 取得地址；defer thunk 通过 env + 偏移访问父帧局部变量
 */
#ifndef YI_GEN_H
#define YI_GEN_H

#include "sema.h"
#include "yir.h"

YirModule *gen_module(Arena *a, Sema *S, Node *program, bool include_tests);

#endif /* YI_GEN_H */
