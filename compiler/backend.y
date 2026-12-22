// ============================================================================
// YI 正式编译器 —— 指令集后端抽象（AsmBackend）
//
// 设计说明：
//   代码生成器（codegen.y）只面向"栈槽 + 抽象操作"：每个值占用一个 8 字节
//   帧内槽，所有运算都以 (输入槽, 输入槽, 输出槽) 形式描述。各 AsmBackend
//   实现负责把这些抽象操作翻译为具体指令集（x86-64 / x86-32 / arm64 /
//   armv7 / riscv64）的汇编文本：
//       * 寄存器选择与调用约定（Win64 / SysV / AAPCS / AAPCS64 / LP64 / cdecl）
//       * 参数放置（寄存器 + 栈）与返回值取值
//       * 虚调用（vtable）与接口调用（yi_itab）的间接跳转
//       * 数据段指令与目标字长（32 位目标指针为 4 字节）
//
//   32 位目标（x86）约定：int / 指针按 4 字节处理，double 仍为 8 字节。
//   对象头大小由 headerSize() 给出（64 位 24 字节，32 位 20 字节）。
// ============================================================================

interface AsmBackend {
    arch(): string
    wordSize(): int
    headerSize(): int

    // ---- 帧 ----
    prologue(frame: int): void
    epilogue(): void
    spillArg(pos: int, off: int, isFloat: bool): void
    loadStackArg(pos: int, off: int): void

    // ---- 基本传送 ----
    copyW(src: int, dst: int): void
    copyD(src: int, dst: int): void
    immW(dst: int, v: int): void
    constD(dst: int, label: string): void

    // ---- 算术 ----
    arithW(op: string, a: int, b: int, dst: int): void
    arithD(op: string, a: int, b: int, dst: int): void
    divW(a: int, b: int, dst: int, rem: bool): void
    negW(off: int): void
    notW(off: int): void
    negD(off: int): void

    // ---- 比较（结果 0/1 写入 dst） ----
    setCmpW(op: string, a: int, b: int, dst: int): void
    setCmpD(op: string, a: int, b: int, dst: int): void

    // ---- 跳转 ----
    jmp(l: string): void
    lbl(l: string): void
    brZero(off: int, l: string): void
    brNonZero(off: int, l: string): void
    brCmpW(op: string, a: int, b: int, l: string): void
    brCmpD(op: string, a: int, b: int, l: string): void

    // ---- 调用 ----
    placeArgs(offs: Vector<int>, floats: Vector<bool>): void
    /* C ABI 实参放置：整数与浮点各自独立计数（混合签名必须用这个） */
    placeArgsC(offs: Vector<int>, floats: Vector<bool>): void
    /* 系统调用：offs[0] = 调用号，offs[1..6] = 实参；返回值在 takeRet 取 */
    syscall(offs: Vector<int>): void
    endArgs(): void
    call(sym: string): void
    /* 间接调用：调用槽 off 里存放的函数地址（用于函数指针/线程入口，无实参） */
    callPtr(off: int): void
    /* 异常展开：槽 frame 指向 [prev, 保存的帧指针, 目标地址]，
     * 恢复帧指针后跳到目标地址（try/catch 用） */
    unwindJump(frame: int): void
    vcallSlot(slot: int): void
    callSlotOfTab(tabOff: int, slot: int): void
    takeRet(dst: int, isFloat: bool): void
    retVal(off: int, isFloat: bool): void
    sitof(intSlot: int, dblSlot: int): void
    ftoi(dblSlot: int, intSlot: int): void

    // ---- 对象与符号 ----
    loadFld(baseSlot: int, off: int, dst: int): void
    storeFld(baseSlot: int, off: int, src: int): void
    /* 按自然宽度访存（w = 1/2/4；w = 8 用上面的整字版本）：
     * sgn = true 时读入按符号扩展，否则零扩展；写回只写低 w 字节。 */
    loadFldN(baseSlot: int, off: int, dst: int, w: int, sgn: bool): void
    storeFldN(baseSlot: int, off: int, src: int, w: int): void
    /* 容器元素寻址：越界（无符号 idx >= len，一并覆盖 idx < 0）跳到 lbad，
     * 否则 dst = 容器数据区 + idx * stride。
     * Vector/Array/Set 的元素是 16 字节装箱值（stride=16），
     * Buffer / String 是 1 字节元素（stride=1）。 */
    elemAddr(coll: int, idx: int, stride: int, dst: int, lbad: string): void
    /* 同上，但元素宽度取自原生数组对象头里的 ESz 字段（int[] / byte[] 等） */
    elemAddrN(coll: int, idx: int, dst: int, lbad: string): void
    addrOf(dst: int, off: int): void
    addrSym(dst: int, sym: string): void
    ldSymD(dst: int, label: string): void

    // ---- 数据段 ----
    sText(): void
    sRo(): void
    sData(): void
    emitWord(v: string): void
    emitDbl(label: string, text: string): void
    emitStr(label: string, s: string): void
    alignTo(n: int): void
}

class BackendTable {
    create(arch: string, os: string, out: Vector<string>): AsmBackend {
        if arch == "x86" {
            return new X86Backend(os, out)
        }
        if arch == "arm64" {
            return new Arm64Backend(os, out)
        }
        if arch == "arm" {
            return new ArmBackend(os, out)
        }
        if arch == "riscv" {
            return new RiscvBackend(os, out)
        }
        return new X64Backend(os, out)
    }
}
