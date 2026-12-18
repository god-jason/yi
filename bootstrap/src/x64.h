/*
 * YIR → x86_64（Win64 ABI）汇编文本
 * 简单可靠策略：所有虚拟寄存器都放在栈槽，使用 rax/rcx/rdx/r8-r11 作为临时寄存器，
 * 不使用任何被调用者保存寄存器（rbp 除外），因此异常展开恢复 rsp/rbp 即可。
 */
#ifndef YI_X64_H
#define YI_X64_H

#include "common.h"
#include "yir.h"

/* 输出汇编到 out；返回 false 表示内部错误 */
bool x64_emit(YirModule *m, const char *main_sym, StrBuf *out, Diag *diag);

#endif /* YI_X64_H */
