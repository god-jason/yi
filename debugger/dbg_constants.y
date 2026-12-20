// ============================================================================
// YI 调试器 —— 平台常量
//
// 把两端调试后端里的魔法数字收敛到一处：INT3 字节、调试事件码、
// CONTEXT 寄存器偏移、Linux ptrace 请求号与常用系统调用号。
// ============================================================================

/* 断点指令与调试继续码 */
enum DbgConst: int {
    Int3 = 204,                 /* 0xCC */
    Continue = 65538,           /* 0x00010002 = DBG_CONTINUE */
    ExceptionBreakpoint = 2147483651,   /* 0x80000003 */
    ExceptionSingleStep = 2147483652    /* 0x80000004 */
}

/* Windows CONTEXT 内常用寄存器偏移（x64） */
enum CtxOff: int {
    Rax = 0x78,
    Rbx = 0x90,
    Rsp = 0x98,
    Rbp = 0xA0,
    Rip = 0xF8,
    EFlags = 0x40
}

/* Linux ptrace 请求号 */
enum PtraceReq: int {
    TraceMe = 0,
    PeekData = 2,
    PokeData = 5,
    Cont = 7,
    SingleStep = 9,
    GetRegs = 12,
    SetRegs = 13,
    Attach = 16,
    Detach = 17
}

/* Linux x86-64 系统调用号 */
enum SysNo: int {
    Read = 0,
    Fork = 57,
    Execve = 59,
    Exit = 60,
    Wait4 = 61,
    Kill = 62,
    Ptrace = 101
}
