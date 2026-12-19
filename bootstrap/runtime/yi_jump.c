/*
 * YI stage-0 运行时：异常上下文跳转
 *
 * yi_throw → yi_jump_ctx(yi_try_frame*)：把栈/帧指针恢复到 try 处保存的值，
 * 再跳到 try 帧里记录的 catch 入口（x64.c 的 YI_TRY_BEGIN 生成的代码写入
 * {prev, rsp, rbp, rip}）。跳转后不返回，因此调用点不再需要栈平衡。
 *
 * 帧布局（见 yi_rt.h 的 yi_try_frame）：0 prev / 8 rsp / 16 rbp / 24 rip。
 */
#include "yi_rt.h"

#if defined(__x86_64__) || defined(_M_X64)
void *yi_jump_ctx(void *ctx) {
    yi_try_frame *fr = (yi_try_frame *)ctx;
    /* 三个字段都在改 rsp 之前读进临时寄存器，避免恢复栈后继续用局部变量地址 */
    __asm__ __volatile__(
        "movq 8(%0), %%r10\n\t"
        "movq 16(%0), %%r11\n\t"
        "movq 24(%0), %%rax\n\t"
        "movq %%r10, %%rsp\n\t"
        "movq %%r11, %%rbp\n\t"
        "jmp *%%rax\n\t"
        :
        : "r"(fr)
        : "memory", "rax", "r10", "r11");
    return 0; /* 不可达 */
}
#else
/* 其它架构的初代编译器尚未接异常展开：直接返回，调用方会走"未捕获异常"路径 */
void *yi_jump_ctx(void *ctx) {
    (void)ctx;
    return 0;
}
#endif
