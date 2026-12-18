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
    placeArgs(offs: Array<int>, floats: Array<bool>): void
    /* C ABI 实参放置：整数与浮点各自独立计数（混合签名必须用这个） */
    placeArgsC(offs: Array<int>, floats: Array<bool>): void
    endArgs(): void
    call(sym: string): void
    vcallSlot(slot: int): void
    callSlotOfTab(tabOff: int, slot: int): void
    takeRet(dst: int, isFloat: bool): void
    retVal(off: int, isFloat: bool): void
    sitof(intSlot: int, dblSlot: int): void
    ftoi(dblSlot: int, intSlot: int): void

    // ---- 对象与符号 ----
    loadFld(baseSlot: int, off: int, dst: int): void
    storeFld(baseSlot: int, off: int, src: int): void

    // 带运行时索引的访存（byte=true 读/写 1 字节，否则 8 字节）
    loadIdx(baseSlot: int, offSlot: int, dst: int, byte: bool): void
    storeIdx(baseSlot: int, offSlot: int, src: int, byte: bool): void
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

// ===========================================================================
// x86-64（Win64 / SysV）：整数 rcx/rdx/r8/r9，浮点 xmm0-3，其余入栈
// ===========================================================================
class X64Backend implements AsmBackend {
    var win: bool = true
    var os: string = "windows"
    var out: Array<string>

    init(os: string, out: Array<string>) {
        this.os = os
        this.win = os == "windows"
        this.out = out
    }

    arch(): string {
        return "x64"
    }

    wordSize(): int {
        return 8
    }

    headerSize(): int {
        return 24
    }

    prologue(frame: int): void {
        this.e("  pushq %rbp")
        this.e("  movq %rsp, %rbp")
        this.e("  subq $" + (string)frame + ", %rsp")
    }

    epilogue(): void {
        this.e("  leave")
        this.e("  ret")
    }

    /* 被调者：把第 pos 个形参落到槽 off */
    spillArg(pos: int, off: int, isFloat: bool): void {
        if isFloat {
            if pos < 4 {
                this.e("  movsd %xmm" + (string)pos + ", " + (string)off + "(%rbp)")
            } else {
                this.e("  movq " + (string)(48 + 8 * (pos - 4)) + "(%rbp), %rax")
                this.e("  movq %rax, " + (string)off + "(%rbp)")
            }
            return
        }
        if pos < 4 {
            this.e("  movq " + this.argReg(pos) + ", " + (string)off + "(%rbp)")
        } else {
            this.e("  movq " + (string)(48 + 8 * (pos - 4)) + "(%rbp), %rax")
            this.e("  movq %rax, " + (string)off + "(%rbp)")
        }
    }

    loadStackArg(pos: int, off: int): void {
        this.e("  movq " + (string)(48 + 8 * (pos - 4)) + "(%rbp), %rax")
        this.e("  movq %rax, " + (string)off + "(%rbp)")
    }

    argReg(i: int): string {
        if i == 0 {
            return "%rcx"
        }
        if i == 1 {
            return "%rdx"
        }
        if i == 2 {
            return "%r8"
        }
        return "%r9"
    }

    copyW(src: int, dst: int): void {
        this.e("  movq " + (string)src + "(%rbp), %rax")
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    copyD(src: int, dst: int): void {
        this.e("  movsd " + (string)src + "(%rbp), %xmm0")
        this.e("  movsd %xmm0, " + (string)dst + "(%rbp)")
    }

    immW(dst: int, v: int): void {
        this.e("  movq $" + (string)v + ", %rax")
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    constD(dst: int, label: string): void {
        this.e("  movsd " + label + "(%rip), %xmm0")
        this.e("  movsd %xmm0, " + (string)dst + "(%rbp)")
    }

    arithW(op: string, a: int, b: int, dst: int): void {
        this.e("  movq " + (string)a + "(%rbp), %rax")
        this.e("  movq " + (string)b + "(%rbp), %rcx")
        if op == "+" {
            this.e("  addq %rcx, %rax")
        } else if op == "-" {
            this.e("  subq %rcx, %rax")
        } else if op == "*" {
            this.e("  imulq %rcx, %rax")
        } else if op == "&" {
            this.e("  andq %rcx, %rax")
        } else if op == "|" {
            this.e("  orq %rcx, %rax")
        } else if op == "^" {
            this.e("  xorq %rcx, %rax")
        } else if op == "<<" {
            this.e("  shlq %cl, %rax")
        } else if op == ">>" {
            this.e("  sarq %cl, %rax")
        }
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    arithD(op: string, a: int, b: int, dst: int): void {
        this.e("  movsd " + (string)a + "(%rbp), %xmm0")
        this.e("  movsd " + (string)b + "(%rbp), %xmm1")
        if op == "+" {
            this.e("  addsd %xmm1, %xmm0")
        } else if op == "-" {
            this.e("  subsd %xmm1, %xmm0")
        } else if op == "*" {
            this.e("  mulsd %xmm1, %xmm0")
        } else {
            this.e("  divsd %xmm1, %xmm0")
        }
        this.e("  movsd %xmm0, " + (string)dst + "(%rbp)")
    }

    divW(a: int, b: int, dst: int, rem: bool): void {
        this.e("  movq " + (string)a + "(%rbp), %rax")
        this.e("  movq " + (string)b + "(%rbp), %rcx")
        this.e("  cqto")
        this.e("  idivq %rcx")
        if rem {
            this.e("  movq %rdx, %rax")
        }
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    negW(off: int): void {
        this.e("  movq " + (string)off + "(%rbp), %rax")
        this.e("  negq %rax")
        this.e("  movq %rax, " + (string)off + "(%rbp)")
    }

    notW(off: int): void {
        this.e("  movq " + (string)off + "(%rbp), %rax")
        this.e("  notq %rax")
        this.e("  movq %rax, " + (string)off + "(%rbp)")
    }

    negD(off: int): void {
        this.e("  movsd " + (string)off + "(%rbp), %xmm0")
        this.e("  movsd .Lnegzero(%rip), %xmm1")
        this.e("  xorpd %xmm1, %xmm0")
        this.e("  movsd %xmm0, " + (string)off + "(%rbp)")
    }

    setCmpW(op: string, a: int, b: int, dst: int): void {
        this.e("  movq " + (string)a + "(%rbp), %rax")
        this.e("  movq " + (string)b + "(%rbp), %rcx")
        this.e("  cmpq %rcx, %rax")
        this.e("  " + this.setcc(op) + " %al")
        this.e("  movzbq %al, %rax")
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    setCmpD(op: string, a: int, b: int, dst: int): void {
        this.e("  movsd " + (string)a + "(%rbp), %xmm0")
        this.e("  movsd " + (string)b + "(%rbp), %xmm1")
        this.e("  ucomisd %xmm1, %xmm0")
        this.e("  " + this.setccF(op) + " %al")
        this.e("  movzbq %al, %rax")
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    /* 浮点比较用无符号条件码：ucomisd 只设置 CF/ZF（不设置 SF/OF） */
    setccF(op: string): string {
        if op == "==" {
            return "sete"
        }
        if op == "!=" {
            return "setne"
        }
        if op == "<" {
            return "setb"
        }
        if op == "<=" {
            return "setbe"
        }
        if op == ">" {
            return "seta"
        }
        return "setae"
    }

    jccF(op: string): string {
        if op == "==" {
            return "je"
        }
        if op == "!=" {
            return "jne"
        }
        if op == "<" {
            return "jb"
        }
        if op == "<=" {
            return "jbe"
        }
        if op == ">" {
            return "ja"
        }
        return "jae"
    }

    setcc(op: string): string {
        if op == "==" {
            return "sete"
        }
        if op == "!=" {
            return "setne"
        }
        if op == "<" {
            return "setl"
        }
        if op == "<=" {
            return "setle"
        }
        if op == ">" {
            return "setg"
        }
        return "setge"
    }

    jcc(op: string): string {
        if op == "==" {
            return "je"
        }
        if op == "!=" {
            return "jne"
        }
        if op == "<" {
            return "jl"
        }
        if op == "<=" {
            return "jle"
        }
        if op == ">" {
            return "jg"
        }
        return "jge"
    }

    jmp(l: string): void {
        this.e("  jmp " + l)
    }

    lbl(l: string): void {
        this.e(l + ":")
    }

    brZero(off: int, l: string): void {
        this.e("  movq " + (string)off + "(%rbp), %rax")
        this.e("  testq %rax, %rax")
        this.e("  je " + l)
    }

    brNonZero(off: int, l: string): void {
        this.e("  movq " + (string)off + "(%rbp), %rax")
        this.e("  testq %rax, %rax")
        this.e("  jne " + l)
    }

    brCmpW(op: string, a: int, b: int, l: string): void {
        this.e("  movq " + (string)a + "(%rbp), %rax")
        this.e("  movq " + (string)b + "(%rbp), %rcx")
        this.e("  cmpq %rcx, %rax")
        this.e("  " + this.jcc(op) + " " + l)
    }

    brCmpD(op: string, a: int, b: int, l: string): void {
        this.e("  movsd " + (string)a + "(%rbp), %xmm0")
        this.e("  movsd " + (string)b + "(%rbp), %xmm1")
        this.e("  ucomisd %xmm1, %xmm0")
        this.e("  " + this.jccF(op) + " " + l)
    }

    placeArgs(offs: Array<int>, floats: Array<bool>): void {
        var i = 0
        while i < offs.length {
            if i < floats.length && floats[i] {
                if i < 4 {
                    this.e("  movsd " + (string)offs[i] + "(%rbp), %xmm" + (string)i)
                } else {
                    this.e("  movsd " + (string)offs[i] + "(%rbp), %xmm4")
                    this.e("  movsd %xmm4, " + (string)(32 + 8 * (i - 4)) + "(%rsp)")
                }
            } else {
                if i < 4 {
                    this.e("  movq " + (string)offs[i] + "(%rbp), " + this.argReg(i))
                } else {
                    this.e("  movq " + (string)offs[i] + "(%rbp), %rax")
                    this.e("  movq %rax, " + (string)(32 + 8 * (i - 4)) + "(%rsp)")
                }
            }
            i += 1
        }
    }

    endArgs(): void {
        /* Win64：调用方不清理栈参数 */
    }

    /* C ABI：整数用 rcx/rdx/r8/r9，浮点用 xmm0-3，各自独立计数；栈上按参数顺序 */
    placeArgsC(offs: Array<int>, floats: Array<bool>): void {
        var ic = 0
        var fc = 0
        var sc = 0
        var i = 0
        while i < offs.length {
            var isFloat = false
            if i < floats.length {
                isFloat = floats[i]
            }
            if isFloat {
                if fc < 4 {
                    this.e("  movsd " + (string)offs[i] + "(%rbp), %xmm" + (string)fc)
                } else {
                    this.e("  movsd " + (string)offs[i] + "(%rbp), %xmm4")
                    this.e("  movsd %xmm4, " + (string)(32 + 8 * sc) + "(%rsp)")
                    sc += 1
                }
                fc += 1
            } else {
                if ic < 4 {
                    this.e("  movq " + (string)offs[i] + "(%rbp), " + this.argReg(ic))
                } else {
                    this.e("  movq " + (string)offs[i] + "(%rbp), %rax")
                    this.e("  movq %rax, " + (string)(32 + 8 * sc) + "(%rsp)")
                    sc += 1
                }
                ic += 1
            }
            i += 1
        }
    }

    call(sym: string): void {
        this.e("  call " + sym)
    }

    vcallSlot(slot: int): void {
        this.e("  movq (%rcx), %rax")
        this.e("  movq (%rax), %r11")
        this.e("  movq " + (string)(8 * slot) + "(%r11), %rax")
        this.e("  call *%rax")
    }

    callSlotOfTab(tabOff: int, slot: int): void {
        this.e("  movq " + (string)tabOff + "(%rbp), %r11")
        this.e("  movq " + (string)(8 * slot) + "(%r11), %rax")
        this.e("  call *%rax")
    }

    takeRet(dst: int, isFloat: bool): void {
        if isFloat {
            this.e("  movsd %xmm0, " + (string)dst + "(%rbp)")
        } else {
            this.e("  movq %rax, " + (string)dst + "(%rbp)")
        }
    }

    retVal(off: int, isFloat: bool): void {
        if isFloat {
            this.e("  movsd " + (string)off + "(%rbp), %xmm0")
        } else {
            this.e("  movq " + (string)off + "(%rbp), %rax")
        }
    }

    sitof(intSlot: int, dblSlot: int): void {
        this.e("  movq " + (string)intSlot + "(%rbp), %rax")
        this.e("  cvtsi2sdq %rax, %xmm0")
        this.e("  movsd %xmm0, " + (string)dblSlot + "(%rbp)")
    }

    ftoi(dblSlot: int, intSlot: int): void {
        this.e("  movsd " + (string)dblSlot + "(%rbp), %xmm0")
        this.e("  cvttsd2si %xmm0, %rax")
        this.e("  movq %rax, " + (string)intSlot + "(%rbp)")
    }

    loadFld(baseSlot: int, off: int, dst: int): void {
        this.e("  movq " + (string)baseSlot + "(%rbp), %rax")
        this.e("  movq " + (string)off + "(%rax), %rax")
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    storeFld(baseSlot: int, off: int, src: int): void {
        this.e("  movq " + (string)baseSlot + "(%rbp), %rax")
        this.e("  movq " + (string)src + "(%rbp), %rcx")
        this.e("  movq %rcx, " + (string)off + "(%rax)")
    }

    /* 带运行时索引的访存：地址 = base + off（1 或 8 字节） */
    loadIdx(baseSlot: int, offSlot: int, dst: int, byte: bool): void {
        this.e("  movq " + (string)baseSlot + "(%rbp), %rax")
        this.e("  movq " + (string)offSlot + "(%rbp), %rcx")
        if byte {
            this.e("  movzbq (%rax,%rcx), %rdx")
        } else {
            this.e("  movq (%rax,%rcx), %rdx")
        }
        this.e("  movq %rdx, " + (string)dst + "(%rbp)")
    }

    storeIdx(baseSlot: int, offSlot: int, src: int, byte: bool): void {
        this.e("  movq " + (string)baseSlot + "(%rbp), %rax")
        this.e("  movq " + (string)offSlot + "(%rbp), %rcx")
        this.e("  movq " + (string)src + "(%rbp), %rdx")
        if byte {
            this.e("  movb %dl, (%rax,%rcx)")
        } else {
            this.e("  movq %rdx, (%rax,%rcx)")
        }
    }

    addrOf(dst: int, off: int): void {
        this.e("  leaq " + (string)off + "(%rbp), %rax")
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    addrSym(dst: int, sym: string): void {
        this.e("  leaq " + sym + "(%rip), %rax")
        this.e("  movq %rax, " + (string)dst + "(%rbp)")
    }

    ldSymD(dst: int, label: string): void {
        this.e("  movsd " + label + "(%rip), %xmm0")
        this.e("  movsd %xmm0, " + (string)dst + "(%rbp)")
    }

    sText(): void {
        this.e("  .text")
    }

    sRo(): void {
        if this.os == "darwin" {
            this.e("  .section __TEXT,__const")
        } else if this.os == "linux" {
            this.e("  .section .rodata")
        } else {
            this.e("  .section .rdata")
        }
    }

    sData(): void {
        if this.os == "darwin" {
            this.e("  .section __DATA,__data")
        } else {
            this.e("  .section .data")
        }
    }

    emitWord(v: string): void {
        this.e("  .quad " + v)
    }

    emitDbl(label: string, text: string): void {
        this.e("  .p2align 3")
        this.e(label + ":")
        this.e("  .double " + text)
    }

    emitStr(label: string, s: string): void {
        this.e(label + ":")
        this.e("  .asciz \"" + s + "\"")
    }

    alignTo(n: int): void {
        this.e("  .p2align " + (string)n)
    }

    e(line: string): void {
        this.out.add(line)
    }
}

// ===========================================================================
// x86-32（i386，cdecl）：所有实参入栈，返回 eax / xmm0
// ===========================================================================
class X86Backend implements AsmBackend {
    var pushed: int = 0
    var os: string = "windows"
    var out: Array<string>

    init(os: string, out: Array<string>) {
        this.pushed = 0
        this.os = os
        this.out = out
    }

    arch(): string {
        return "x86"
    }

    wordSize(): int {
        return 4
    }

    headerSize(): int {
        return 20
    }

    prologue(frame: int): void {
        this.e("  pushl %ebp")
        this.e("  movl %esp, %ebp")
        this.e("  subl $" + (string)frame + ", %esp")
        this.e("  andl $-16, %esp")
    }

    epilogue(): void {
        this.e("  movl %ebp, %esp")
        this.e("  popl %ebp")
        this.e("  ret")
    }

    spillArg(pos: int, off: int, isFloat: bool): void {
        var src = 8 + 4 * pos
        if isFloat {
            this.e("  movsd " + (string)src + "(%ebp), %xmm0")
            this.e("  movsd %xmm0, " + (string)off + "(%ebp)")
        } else {
            this.e("  movl " + (string)src + "(%ebp), %eax")
            this.e("  movl %eax, " + (string)off + "(%ebp)")
        }
    }

    loadStackArg(pos: int, off: int): void {
        this.spillArg(pos, off, false)
    }

    copyW(src: int, dst: int): void {
        this.e("  movl " + (string)src + "(%ebp), %eax")
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    copyD(src: int, dst: int): void {
        this.e("  movsd " + (string)src + "(%ebp), %xmm0")
        this.e("  movsd %xmm0, " + (string)dst + "(%ebp)")
    }

    immW(dst: int, v: int): void {
        this.e("  movl $" + (string)v + ", %eax")
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    constD(dst: int, label: string): void {
        this.e("  movsd " + label + ", %xmm0")
        this.e("  movsd %xmm0, " + (string)dst + "(%ebp)")
    }

    arithW(op: string, a: int, b: int, dst: int): void {
        this.e("  movl " + (string)a + "(%ebp), %eax")
        this.e("  movl " + (string)b + "(%ebp), %ecx")
        if op == "+" {
            this.e("  addl %ecx, %eax")
        } else if op == "-" {
            this.e("  subl %ecx, %eax")
        } else if op == "*" {
            this.e("  imull %ecx, %eax")
        } else if op == "&" {
            this.e("  andl %ecx, %eax")
        } else if op == "|" {
            this.e("  orl %ecx, %eax")
        } else if op == "^" {
            this.e("  xorl %ecx, %eax")
        } else if op == "<<" {
            this.e("  shll %cl, %eax")
        } else if op == ">>" {
            this.e("  sarl %cl, %eax")
        }
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    arithD(op: string, a: int, b: int, dst: int): void {
        this.e("  movsd " + (string)a + "(%ebp), %xmm0")
        this.e("  movsd " + (string)b + "(%ebp), %xmm1")
        if op == "+" {
            this.e("  addsd %xmm1, %xmm0")
        } else if op == "-" {
            this.e("  subsd %xmm1, %xmm0")
        } else if op == "*" {
            this.e("  mulsd %xmm1, %xmm0")
        } else {
            this.e("  divsd %xmm1, %xmm0")
        }
        this.e("  movsd %xmm0, " + (string)dst + "(%ebp)")
    }

    divW(a: int, b: int, dst: int, rem: bool): void {
        this.e("  movl " + (string)a + "(%ebp), %eax")
        this.e("  cltd")
        this.e("  movl " + (string)b + "(%ebp), %ecx")
        this.e("  idivl %ecx")
        if rem {
            this.e("  movl %edx, %eax")
        }
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    negW(off: int): void {
        this.e("  movl " + (string)off + "(%ebp), %eax")
        this.e("  negl %eax")
        this.e("  movl %eax, " + (string)off + "(%ebp)")
    }

    notW(off: int): void {
        this.e("  movl " + (string)off + "(%ebp), %eax")
        this.e("  notl %eax")
        this.e("  movl %eax, " + (string)off + "(%ebp)")
    }

    negD(off: int): void {
        this.e("  movsd " + (string)off + "(%ebp), %xmm0")
        this.e("  movsd .Lnegzero, %xmm1")
        this.e("  xorpd %xmm1, %xmm0")
        this.e("  movsd %xmm0, " + (string)off + "(%ebp)")
    }

    setCmpW(op: string, a: int, b: int, dst: int): void {
        this.e("  movl " + (string)a + "(%ebp), %eax")
        this.e("  cmpl " + (string)b + "(%ebp), %eax")
        this.e("  " + this.setcc(op) + " %al")
        this.e("  movzbl %al, %eax")
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    setCmpD(op: string, a: int, b: int, dst: int): void {
        this.e("  movsd " + (string)a + "(%ebp), %xmm0")
        this.e("  movsd " + (string)b + "(%ebp), %xmm1")
        this.e("  ucomisd %xmm1, %xmm0")
        this.e("  " + this.setccF(op) + " %al")
        this.e("  movzbl %al, %eax")
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    /* 浮点比较用无符号条件码：ucomisd 只设置 CF/ZF（不设置 SF/OF） */
    setccF(op: string): string {
        if op == "==" {
            return "sete"
        }
        if op == "!=" {
            return "setne"
        }
        if op == "<" {
            return "setb"
        }
        if op == "<=" {
            return "setbe"
        }
        if op == ">" {
            return "seta"
        }
        return "setae"
    }

    jccF(op: string): string {
        if op == "==" {
            return "je"
        }
        if op == "!=" {
            return "jne"
        }
        if op == "<" {
            return "jb"
        }
        if op == "<=" {
            return "jbe"
        }
        if op == ">" {
            return "ja"
        }
        return "jae"
    }

    setcc(op: string): string {
        if op == "==" {
            return "sete"
        }
        if op == "!=" {
            return "setne"
        }
        if op == "<" {
            return "setl"
        }
        if op == "<=" {
            return "setle"
        }
        if op == ">" {
            return "setg"
        }
        return "setge"
    }

    jcc(op: string): string {
        if op == "==" {
            return "je"
        }
        if op == "!=" {
            return "jne"
        }
        if op == "<" {
            return "jl"
        }
        if op == "<=" {
            return "jle"
        }
        if op == ">" {
            return "jg"
        }
        return "jge"
    }

    jmp(l: string): void {
        this.e("  jmp " + l)
    }

    lbl(l: string): void {
        this.e(l + ":")
    }

    brZero(off: int, l: string): void {
        this.e("  movl " + (string)off + "(%ebp), %eax")
        this.e("  testl %eax, %eax")
        this.e("  je " + l)
    }

    brNonZero(off: int, l: string): void {
        this.e("  movl " + (string)off + "(%ebp), %eax")
        this.e("  testl %eax, %eax")
        this.e("  jne " + l)
    }

    brCmpW(op: string, a: int, b: int, l: string): void {
        this.e("  movl " + (string)a + "(%ebp), %eax")
        this.e("  cmpl " + (string)b + "(%ebp), %eax")
        this.e("  " + this.jcc(op) + " " + l)
    }

    brCmpD(op: string, a: int, b: int, l: string): void {
        this.e("  movsd " + (string)a + "(%ebp), %xmm0")
        this.e("  movsd " + (string)b + "(%ebp), %xmm1")
        this.e("  ucomisd %xmm1, %xmm0")
        this.e("  " + this.jccF(op) + " " + l)
    }

    /* cdecl：全部实参按逆序入栈；保持 16 字节对齐 */
    placeArgs(offs: Array<int>, floats: Array<bool>): void {
        var bytes = 0
        var i = 0
        while i < offs.length {
            if i < floats.length && floats[i] {
                bytes += 8
            } else {
                bytes += 4
            }
            i += 1
        }
        var pad = (16 - bytes % 16) % 16
        if pad > 0 {
            this.e("  subl $" + (string)pad + ", %esp")
        }
        this.pushed = bytes + pad
        i = offs.length - 1
        while i >= 0 {
            if i < floats.length && floats[i] {
                this.e("  movsd " + (string)offs[i] + "(%ebp), %xmm0")
                this.e("  subl $8, %esp")
                this.e("  movsd %xmm0, (%esp)")
            } else {
                this.e("  movl " + (string)offs[i] + "(%ebp), %eax")
                this.e("  pushl %eax")
            }
            i -= 1
        }
    }

    endArgs(): void {
        if this.pushed > 0 {
            this.e("  addl $" + (string)this.pushed + ", %esp")
            this.pushed = 0
        }
    }

    /* C ABI 混合签名：沿用同一套位置约定（x86-32 全部走栈） */
    placeArgsC(offs: Array<int>, floats: Array<bool>): void {
        this.placeArgs(offs, floats)
    }

    call(sym: string): void {
        this.e("  call " + sym)
    }

    /* 接收者在栈顶（placeArgs 最后压入 a0） */
    vcallSlot(slot: int): void {
        this.e("  movl (%esp), %eax")
        this.e("  movl (%eax), %eax")
        this.e("  movl (%eax), %eax")
        this.e("  movl " + (string)(4 * slot) + "(%eax), %eax")
        this.e("  call *%eax")
    }

    callSlotOfTab(tabOff: int, slot: int): void {
        this.e("  movl " + (string)tabOff + "(%ebp), %eax")
        this.e("  movl " + (string)(4 * slot) + "(%eax), %eax")
        this.e("  call *%eax")
    }

    takeRet(dst: int, isFloat: bool): void {
        if isFloat {
            this.e("  movsd %xmm0, " + (string)dst + "(%ebp)")
        } else {
            this.e("  movl %eax, " + (string)dst + "(%ebp)")
        }
    }

    retVal(off: int, isFloat: bool): void {
        if isFloat {
            this.e("  movsd " + (string)off + "(%ebp), %xmm0")
        } else {
            this.e("  movl " + (string)off + "(%ebp), %eax")
        }
    }

    sitof(intSlot: int, dblSlot: int): void {
        this.e("  movl " + (string)intSlot + "(%ebp), %eax")
        this.e("  cvtsi2sd %eax, %xmm0")
        this.e("  movsd %xmm0, " + (string)dblSlot + "(%ebp)")
    }

    ftoi(dblSlot: int, intSlot: int): void {
        this.e("  movsd " + (string)dblSlot + "(%ebp), %xmm0")
        this.e("  cvttsd2si %xmm0, %eax")
        this.e("  movl %eax, " + (string)intSlot + "(%ebp)")
    }

    loadFld(baseSlot: int, off: int, dst: int): void {
        this.e("  movl " + (string)baseSlot + "(%ebp), %eax")
        this.e("  movl " + (string)off + "(%eax), %eax")
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    storeFld(baseSlot: int, off: int, src: int): void {
        this.e("  movl " + (string)baseSlot + "(%ebp), %eax")
        this.e("  movl " + (string)src + "(%ebp), %ecx")
        this.e("  movl %ecx, " + (string)off + "(%eax)")
    }

    loadIdx(baseSlot: int, offSlot: int, dst: int, byte: bool): void {
        this.e("  movl " + (string)baseSlot + "(%ebp), %eax")
        this.e("  movl " + (string)offSlot + "(%ebp), %ecx")
        if byte {
            this.e("  movzbl (%eax,%ecx), %edx")
        } else {
            this.e("  movl (%eax,%ecx), %edx")
        }
        this.e("  movl %edx, " + (string)dst + "(%ebp)")
    }

    storeIdx(baseSlot: int, offSlot: int, src: int, byte: bool): void {
        this.e("  movl " + (string)baseSlot + "(%ebp), %eax")
        this.e("  movl " + (string)offSlot + "(%ebp), %ecx")
        this.e("  movl " + (string)src + "(%ebp), %edx")
        if byte {
            this.e("  movb %dl, (%eax,%ecx)")
        } else {
            this.e("  movl %edx, (%eax,%ecx)")
        }
    }

    addrOf(dst: int, off: int): void {
        this.e("  leal " + (string)off + "(%ebp), %eax")
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    addrSym(dst: int, sym: string): void {
        this.e("  movl $" + sym + ", %eax")
        this.e("  movl %eax, " + (string)dst + "(%ebp)")
    }

    ldSymD(dst: int, label: string): void {
        this.e("  movsd " + label + ", %xmm0")
        this.e("  movsd %xmm0, " + (string)dst + "(%ebp)")
    }

    sText(): void {
        this.e("  .text")
    }

    sRo(): void {
        this.e("  .section .rdata")
    }

    sData(): void {
        this.e("  .section .data")
    }

    emitWord(v: string): void {
        this.e("  .long " + v)
    }

    emitDbl(label: string, text: string): void {
        this.e("  .p2align 3")
        this.e(label + ":")
        this.e("  .double " + text)
    }

    emitStr(label: string, s: string): void {
        this.e(label + ":")
        this.e("  .asciz \"" + s + "\"")
    }

    alignTo(n: int): void {
        this.e("  .p2align " + (string)n)
    }

    e(line: string): void {
        this.out.add(line)
    }
}

// ===========================================================================
// arm64（AArch64）：x0-x7 传参，x0 返回，x29 帧，x30 链接寄存器
//   栈槽访问统一先算地址（sub x9, x29, #abs），避免 ldr/str 9 位偏移限制。
// ===========================================================================
class Arm64Backend implements AsmBackend {
    var os: string = "windows"
    var out: Array<string>

    init(os: string, out: Array<string>) {
        this.os = os
        this.out = out
    }

    arch(): string {
        return "arm64"
    }

    wordSize(): int {
        return 8
    }

    headerSize(): int {
        return 24
    }

    e(line: string): void {
        this.out.add(line)
    }

    /* 槽地址 -> 物理寄存器 reg（reg 必须是 x9/x10/x11 之一） */
    slotAddr(off: int, reg: string): void {
        var a = -off
        if a <= 4095 {
            this.e("  sub " + reg + ", x29, #" + (string)a)
            return
        }
        this.e("  movz " + reg + ", #" + (string)(a % 65536))
        if a > 65535 {
            this.e("  movk " + reg + ", #" + (string)(a / 65536) + ", lsl #16")
        }
        this.e("  sub " + reg + ", x29, " + reg)
    }

    /* 加载/存储一个 64 位槽 */
    ldSlot(off: int, reg: string): void {
        this.slotAddr(off, "x11")
        this.e("  ldr " + reg + ", [x11]")
    }

    stSlot(off: int, reg: string): void {
        this.slotAddr(off, "x11")
        this.e("  str " + reg + ", [x11]")
    }

    ldSlotD(off: int, dreg: string): void {
        this.slotAddr(off, "x11")
        this.e("  ldr " + dreg + ", [x11]")
    }

    stSlotD(off: int, dreg: string): void {
        this.slotAddr(off, "x11")
        this.e("  str " + dreg + ", [x11]")
    }

    prologue(frame: int): void {
        this.e("  stp x29, x30, [sp, #-16]!")
        this.e("  mov x29, sp")
        this.e("  sub sp, sp, #" + (string)frame)
    }

    epilogue(): void {
        this.e("  mov sp, x29")
        this.e("  ldp x29, x30, [sp], #16")
        this.e("  ret")
    }

    spillArg(pos: int, off: int, isFloat: bool): void {
        if isFloat {
            if pos < 8 {
                this.stSlotD(off, "d" + (string)pos)
            } else {
                this.e("  ldr d0, [x29, #" + (string)(16 + 8 * (pos - 8)) + "]")
                this.stSlotD(off, "d0")
            }
            return
        }
        if pos < 8 {
            this.stSlot(off, "x" + (string)pos)
        } else {
            this.e("  ldr x9, [x29, #" + (string)(16 + 8 * (pos - 8)) + "]")
            this.stSlot(off, "x9")
        }
    }

    loadStackArg(pos: int, off: int): void {
        this.e("  ldr x9, [x29, #" + (string)(16 + 8 * (pos - 8)) + "]")
        this.stSlot(off, "x9")
    }

    copyW(src: int, dst: int): void {
        this.ldSlot(src, "x9")
        this.stSlot(dst, "x9")
    }

    copyD(src: int, dst: int): void {
        this.ldSlotD(src, "d0")
        this.stSlotD(dst, "d0")
    }

    immW(dst: int, v: int): void {
        this.e("  mov x9, #" + (string)v)
        this.stSlot(dst, "x9")
    }

    constD(dst: int, label: string): void {
        this.e("  adrp x9, " + label)
        this.e("  add x9, x9, :lo12:" + label)
        this.e("  ldr d0, [x9]")
        this.stSlotD(dst, "d0")
    }

    arithW(op: string, a: int, b: int, dst: int): void {
        this.ldSlot(a, "x9")
        this.ldSlot(b, "x10")
        if op == "+" {
            this.e("  add x9, x9, x10")
        } else if op == "-" {
            this.e("  sub x9, x9, x10")
        } else if op == "*" {
            this.e("  mul x9, x9, x10")
        } else if op == "&" {
            this.e("  and x9, x9, x10")
        } else if op == "|" {
            this.e("  orr x9, x9, x10")
        } else if op == "^" {
            this.e("  eor x9, x9, x10")
        } else if op == "<<" {
            this.e("  lsl x9, x9, x10")
        } else if op == ">>" {
            this.e("  asr x9, x9, x10")
        }
        this.stSlot(dst, "x9")
    }

    arithD(op: string, a: int, b: int, dst: int): void {
        this.ldSlotD(a, "d0")
        this.ldSlotD(b, "d1")
        if op == "+" {
            this.e("  fadd d0, d0, d1")
        } else if op == "-" {
            this.e("  fsub d0, d0, d1")
        } else if op == "*" {
            this.e("  fmul d0, d0, d1")
        } else {
            this.e("  fdiv d0, d0, d1")
        }
        this.stSlotD(dst, "d0")
    }

    divW(a: int, b: int, dst: int, rem: bool): void {
        this.ldSlot(a, "x9")
        this.ldSlot(b, "x10")
        if rem {
            this.e("  sdiv x11, x9, x10")
            this.e("  msub x9, x11, x10, x9")
        } else {
            this.e("  sdiv x9, x9, x10")
        }
        this.stSlot(dst, "x9")
    }

    negW(off: int): void {
        this.ldSlot(off, "x9")
        this.e("  neg x9, x9")
        this.stSlot(off, "x9")
    }

    notW(off: int): void {
        this.ldSlot(off, "x9")
        this.e("  mvn x9, x9")
        this.stSlot(off, "x9")
    }

    negD(off: int): void {
        this.ldSlotD(off, "d0")
        this.e("  fneg d0, d0")
        this.stSlotD(off, "d0")
    }

    setCmpW(op: string, a: int, b: int, dst: int): void {
        this.ldSlot(a, "x9")
        this.ldSlot(b, "x10")
        this.e("  cmp x9, x10")
        this.e("  cset x9, " + this.cond(op))
        this.stSlot(dst, "x9")
    }

    setCmpD(op: string, a: int, b: int, dst: int): void {
        this.ldSlotD(a, "d0")
        this.ldSlotD(b, "d1")
        this.e("  fcmp d0, d1")
        this.e("  cset x9, " + this.cond(op))
        this.stSlot(dst, "x9")
    }

    cond(op: string): string {
        if op == "==" {
            return "eq"
        }
        if op == "!=" {
            return "ne"
        }
        if op == "<" {
            return "lt"
        }
        if op == "<=" {
            return "le"
        }
        if op == ">" {
            return "gt"
        }
        return "ge"
    }

    jmp(l: string): void {
        this.e("  b " + l)
    }

    lbl(l: string): void {
        this.e(l + ":")
    }

    brZero(off: int, l: string): void {
        this.ldSlot(off, "x9")
        this.e("  cbz x9, " + l)
    }

    brNonZero(off: int, l: string): void {
        this.ldSlot(off, "x9")
        this.e("  cbnz x9, " + l)
    }

    brCmpW(op: string, a: int, b: int, l: string): void {
        this.ldSlot(a, "x9")
        this.ldSlot(b, "x10")
        this.e("  cmp x9, x10")
        this.e("  b." + this.cond(op) + " " + l)
    }

    brCmpD(op: string, a: int, b: int, l: string): void {
        this.ldSlotD(a, "d0")
        this.ldSlotD(b, "d1")
        this.e("  fcmp d0, d1")
        this.e("  b." + this.cond(op) + " " + l)
    }

    placeArgs(offs: Array<int>, floats: Array<bool>): void {
        var i = 0
        while i < offs.length {
            if i < floats.length && floats[i] {
                if i < 8 {
                    this.ldSlotD(offs[i], "d" + (string)i)
                } else {
                    this.ldSlotD(offs[i], "d0")
                    this.e("  str d0, [sp, #" + (string)(8 * (i - 8)) + "]")
                }
            } else {
                if i < 8 {
                    this.ldSlot(offs[i], "x" + (string)i)
                } else {
                    this.ldSlot(offs[i], "x9")
                    this.e("  str x9, [sp, #" + (string)(8 * (i - 8)) + "]")
                }
            }
            i += 1
        }
    }

    endArgs(): void {
    }

    /* C ABI 混合签名：沿用同一套位置约定（该目标未做独立计数） */
    placeArgsC(offs: Array<int>, floats: Array<bool>): void {
        this.placeArgs(offs, floats)
    }

    call(sym: string): void {
        this.e("  bl " + sym)
    }

    vcallSlot(slot: int): void {
        this.e("  ldr x9, [x0]")
        this.e("  ldr x9, [x9]")
        this.e("  ldr x9, [x9, #" + (string)(8 * slot) + "]")
        this.e("  blr x9")
    }

    callSlotOfTab(tabOff: int, slot: int): void {
        this.ldSlot(tabOff, "x10")
        this.e("  ldr x9, [x10, #" + (string)(8 * slot) + "]")
        this.e("  blr x9")
    }

    takeRet(dst: int, isFloat: bool): void {
        if isFloat {
            this.stSlotD(dst, "d0")
        } else {
            this.stSlot(dst, "x0")
        }
    }

    retVal(off: int, isFloat: bool): void {
        if isFloat {
            this.ldSlotD(off, "d0")
        } else {
            this.ldSlot(off, "x0")
        }
    }

    sitof(intSlot: int, dblSlot: int): void {
        this.ldSlot(intSlot, "x9")
        this.e("  scvtf d0, x9")
        this.stSlotD(dblSlot, "d0")
    }

    ftoi(dblSlot: int, intSlot: int): void {
        this.ldSlotD(dblSlot, "d0")
        this.e("  fcvtzs x9, d0")
        this.stSlot(intSlot, "x9")
    }

    loadFld(baseSlot: int, off: int, dst: int): void {
        this.ldSlot(baseSlot, "x10")
        this.e("  ldr x9, [x10, #" + (string)off + "]")
        this.stSlot(dst, "x9")
    }

    storeFld(baseSlot: int, off: int, src: int): void {
        this.ldSlot(baseSlot, "x10")
        this.ldSlot(src, "x9")
        this.e("  str x9, [x10, #" + (string)off + "]")
    }

    loadIdx(baseSlot: int, offSlot: int, dst: int, byte: bool): void {
        this.ldSlot(baseSlot, "x10")
        this.ldSlot(offSlot, "x11")
        this.e("  add x10, x10, x11")
        if byte {
            this.e("  ldrb w9, [x10]")
        } else {
            this.e("  ldr x9, [x10]")
        }
        this.stSlot(dst, "x9")
    }

    storeIdx(baseSlot: int, offSlot: int, src: int, byte: bool): void {
        this.ldSlot(baseSlot, "x10")
        this.ldSlot(offSlot, "x11")
        this.e("  add x10, x10, x11")
        this.ldSlot(src, "x9")
        if byte {
            this.e("  strb w9, [x10]")
        } else {
            this.e("  str x9, [x10]")
        }
    }

    addrOf(dst: int, off: int): void {
        this.slotAddr(off, "x9")
        this.stSlot(dst, "x9")
    }

    addrSym(dst: int, sym: string): void {
        this.e("  adrp x9, " + sym)
        this.e("  add x9, x9, :lo12:" + sym)
        this.stSlot(dst, "x9")
    }

    ldSymD(dst: int, label: string): void {
        this.e("  adrp x9, " + label)
        this.e("  add x9, x9, :lo12:" + label)
        this.e("  ldr d0, [x9]")
        this.stSlotD(dst, "d0")
    }

    sText(): void {
        this.e("  .text")
    }

    sRo(): void {
        if this.os == "darwin" {
            this.e("  .section __TEXT,__const")
        } else {
            this.e("  .section .rodata")
        }
    }

    sData(): void {
        if this.os == "darwin" {
            this.e("  .section __DATA,__data")
        } else {
            this.e("  .section .data")
        }
    }

    emitWord(v: string): void {
        this.e("  .quad " + v)
    }

    emitDbl(label: string, text: string): void {
        this.e("  .align 3")
        this.e(label + ":")
        this.e("  .double " + text)
    }

    emitStr(label: string, s: string): void {
        this.e(label + ":")
        this.e("  .asciz \"" + s + "\"")
    }

    alignTo(n: int): void {
        this.e("  .p2align " + (string)n)
    }
}

// ===========================================================================
// armv7（AAPCS）：r0-r3 传参，r0 返回，r11 帧；浮点用 VFP d0-d7
//   r4/r5 作为临时寄存器，在序言中保存。
// ===========================================================================
class ArmBackend implements AsmBackend {
    var os: string = "linux"
    var out: Array<string>
    var pushed: int = 0

    init(os: string, out: Array<string>) {
        this.os = os
        this.out = out
        this.pushed = 0
    }

    arch(): string {
        return "arm"
    }

    wordSize(): int {
        return 4
    }

    headerSize(): int {
        return 20
    }

    e(line: string): void {
        this.out.add(line)
    }

    ldSlot(off: int, r: string): void {
        var a = -off
        if a <= 4095 {
            this.e("  ldr " + r + ", [r11, #-" + (string)a + "]")
            return
        }
        this.e("  movw " + r + ", #" + (string)(a % 65536))
        if a > 65535 {
            this.e("  movt " + r + ", #" + (string)(a / 65536))
        }
        this.e("  sub " + r + ", r11, " + r)
        this.e("  ldr " + r + ", [" + r + "]")
    }

    stSlot(off: int, r: string): void {
        var a = -off
        if a <= 4095 {
            this.e("  str " + r + ", [r11, #-" + (string)a + "]")
            return
        }
        this.e("  movw r12, #" + (string)(a % 65536))
        if a > 65535 {
            this.e("  movt r12, #" + (string)(a / 65536))
        }
        this.e("  sub r12, r11, r12")
        this.e("  str " + r + ", [r12]")
    }

    prologue(frame: int): void {
        this.e("  push {r4, r5, r11, lr}")
        this.e("  mov r11, sp")
        this.e("  sub sp, sp, #" + (string)frame)
    }

    epilogue(): void {
        this.e("  mov sp, r11")
        this.e("  pop {r4, r5, r11, pc}")
    }

    spillArg(pos: int, off: int, isFloat: bool): void {
        if isFloat {
            if pos < 4 {
                this.stSlotD(off, "d" + (string)pos)
            } else {
                this.e("  ldr r4, [r11, #" + (string)(8 + 4 * pos) + "]")
                this.e("  ldr r5, [r11, #" + (string)(12 + 4 * pos) + "]")
                this.e("  vmov d0, r4, r5")
                this.stSlotD(off, "d0")
            }
            return
        }
        if pos < 4 {
            this.stSlot(off, "r" + (string)pos)
        } else {
            this.e("  ldr r4, [r11, #" + (string)(8 + 4 * pos) + "]")
            this.stSlot(off, "r4")
        }
    }

    loadStackArg(pos: int, off: int): void {
        this.e("  ldr r4, [r11, #" + (string)(8 + 4 * pos) + "]")
        this.stSlot(off, "r4")
    }

    stSlotD(off: int, d: string): void {
        var a = -off
        this.e("  movw r12, #" + (string)(a % 65536))
        if a > 65535 {
            this.e("  movt r12, #" + (string)(a / 65536))
        }
        this.e("  sub r12, r11, r12")
        this.e("  vstr " + d + ", [r12]")
    }

    ldSlotD(off: int, d: string): void {
        var a = -off
        this.e("  movw r12, #" + (string)(a % 65536))
        if a > 65535 {
            this.e("  movt r12, #" + (string)(a / 65536))
        }
        this.e("  sub r12, r11, r12")
        this.e("  vldr " + d + ", [r12]")
    }

    copyW(src: int, dst: int): void {
        this.ldSlot(src, "r4")
        this.stSlot(dst, "r4")
    }

    copyD(src: int, dst: int): void {
        this.ldSlotD(src, "d0")
        this.stSlotD(dst, "d0")
    }

    immW(dst: int, v: int): void {
        this.e("  movw r4, #" + (string)(v % 65536))
        this.e("  movt r4, #" + (string)(v / 65536))
        this.stSlot(dst, "r4")
    }

    constD(dst: int, label: string): void {
        this.e("  ldr r4, =" + label)
        this.e("  vldr d0, [r4]")
        this.stSlotD(dst, "d0")
    }

    arithW(op: string, a: int, b: int, dst: int): void {
        this.ldSlot(a, "r4")
        this.ldSlot(b, "r5")
        if op == "+" {
            this.e("  add r4, r4, r5")
        } else if op == "-" {
            this.e("  sub r4, r4, r5")
        } else if op == "*" {
            this.e("  mul r4, r4, r5")
        } else if op == "&" {
            this.e("  and r4, r4, r5")
        } else if op == "|" {
            this.e("  orr r4, r4, r5")
        } else if op == "^" {
            this.e("  eor r4, r4, r5")
        } else if op == "<<" {
            this.e("  lsl r4, r4, r5")
        } else if op == ">>" {
            this.e("  asr r4, r4, r5")
        }
        this.stSlot(dst, "r4")
    }

    arithD(op: string, a: int, b: int, dst: int): void {
        this.ldSlotD(a, "d0")
        this.ldSlotD(b, "d1")
        if op == "+" {
            this.e("  vadd.f64 d0, d0, d1")
        } else if op == "-" {
            this.e("  vsub.f64 d0, d0, d1")
        } else if op == "*" {
            this.e("  vmul.f64 d0, d0, d1")
        } else {
            this.e("  vdiv.f64 d0, d0, d1")
        }
        this.stSlotD(dst, "d0")
    }

    divW(a: int, b: int, dst: int, rem: bool): void {
        this.ldSlot(a, "r4")
        this.ldSlot(b, "r5")
        if rem {
            this.e("  sdiv r12, r4, r5")
            this.e("  mul r12, r12, r5")
            this.e("  sub r4, r4, r12")
        } else {
            this.e("  sdiv r4, r4, r5")
        }
        this.stSlot(dst, "r4")
    }

    negW(off: int): void {
        this.ldSlot(off, "r4")
        this.e("  rsb r4, r4, #0")
        this.stSlot(off, "r4")
    }

    notW(off: int): void {
        this.ldSlot(off, "r4")
        this.e("  mvn r4, r4")
        this.stSlot(off, "r4")
    }

    negD(off: int): void {
        this.ldSlotD(off, "d0")
        this.e("  vneg.f64 d0, d0")
        this.stSlotD(off, "d0")
    }

    setCmpW(op: string, a: int, b: int, dst: int): void {
        this.ldSlot(a, "r4")
        this.ldSlot(b, "r5")
        this.e("  cmp r4, r5")
        this.e("  mov r4, #0")
        this.e("  mov" + this.cond(op) + " r4, #1")
        this.stSlot(dst, "r4")
    }

    setCmpD(op: string, a: int, b: int, dst: int): void {
        this.ldSlotD(a, "d0")
        this.ldSlotD(b, "d1")
        this.e("  vcmp.f64 d0, d1")
        this.e("  vmrs APSR_nzcv, fpscr")
        this.e("  mov r4, #0")
        this.e("  mov" + this.cond(op) + " r4, #1")
        this.stSlot(dst, "r4")
    }

    cond(op: string): string {
        if op == "==" {
            return "eq"
        }
        if op == "!=" {
            return "ne"
        }
        if op == "<" {
            return "lt"
        }
        if op == "<=" {
            return "le"
        }
        if op == ">" {
            return "gt"
        }
        return "ge"
    }

    jmp(l: string): void {
        this.e("  b " + l)
    }

    lbl(l: string): void {
        this.e(l + ":")
    }

    brZero(off: int, l: string): void {
        this.ldSlot(off, "r4")
        this.e("  cmp r4, #0")
        this.e("  beq " + l)
    }

    brNonZero(off: int, l: string): void {
        this.ldSlot(off, "r4")
        this.e("  cmp r4, #0")
        this.e("  bne " + l)
    }

    brCmpW(op: string, a: int, b: int, l: string): void {
        this.ldSlot(a, "r4")
        this.ldSlot(b, "r5")
        this.e("  cmp r4, r5")
        this.e("  b" + this.cond(op) + " " + l)
    }

    brCmpD(op: string, a: int, b: int, l: string): void {
        this.ldSlotD(a, "d0")
        this.ldSlotD(b, "d1")
        this.e("  vcmp.f64 d0, d1")
        this.e("  vmrs APSR_nzcv, fpscr")
        this.e("  b" + this.cond(op) + " " + l)
    }

    placeArgs(offs: Array<int>, floats: Array<bool>): void {
        var i = 0
        while i < offs.length {
            if i < floats.length && floats[i] {
                if i < 4 {
                    this.ldSlotD(offs[i], "d" + (string)i)
                } else {
                    this.ldSlotD(offs[i], "d0")
                    this.e("  sub sp, sp, #8")
                    this.e("  vstr d0, [sp]")
                    this.pushed += 8
                }
            } else {
                if i < 4 {
                    this.ldSlot(offs[i], "r" + (string)i)
                } else {
                    this.ldSlot(offs[i], "r4")
                    this.e("  push {r4}")
                    this.pushed += 4
                }
            }
            i += 1
        }
    }

    endArgs(): void {
        if this.pushed > 0 {
            this.e("  add sp, sp, #" + (string)this.pushed)
            this.pushed = 0
        }
    }

    /* C ABI 混合签名：沿用同一套位置约定（该目标未做独立计数） */
    placeArgsC(offs: Array<int>, floats: Array<bool>): void {
        this.placeArgs(offs, floats)
    }

    call(sym: string): void {
        this.e("  bl " + sym)
    }

    vcallSlot(slot: int): void {
        this.e("  ldr r12, [r0]")
        this.e("  ldr r12, [r12]")
        this.e("  ldr r12, [r12, #" + (string)(4 * slot) + "]")
        this.e("  blx r12")
    }

    callSlotOfTab(tabOff: int, slot: int): void {
        this.ldSlot(tabOff, "r12")
        this.e("  ldr r12, [r12, #" + (string)(4 * slot) + "]")
        this.e("  blx r12")
    }

    takeRet(dst: int, isFloat: bool): void {
        if isFloat {
            this.stSlotD(dst, "d0")
        } else {
            this.stSlot(dst, "r0")
        }
    }

    retVal(off: int, isFloat: bool): void {
        if isFloat {
            this.ldSlotD(off, "d0")
        } else {
            this.ldSlot(off, "r0")
        }
    }

    sitof(intSlot: int, dblSlot: int): void {
        this.ldSlot(intSlot, "r4")
        this.e("  vmov s0, r4")
        this.e("  vcvt.f64.s32 d0, s0")
        this.stSlotD(dblSlot, "d0")
    }

    ftoi(dblSlot: int, intSlot: int): void {
        this.ldSlotD(dblSlot, "d0")
        this.e("  vcvt.s32.f64 s0, d0")
        this.e("  vmov r4, s0")
        this.stSlot(intSlot, "r4")
    }

    loadFld(baseSlot: int, off: int, dst: int): void {
        this.ldSlot(baseSlot, "r4")
        this.e("  ldr r4, [r4, #" + (string)off + "]")
        this.stSlot(dst, "r4")
    }

    storeFld(baseSlot: int, off: int, src: int): void {
        this.ldSlot(baseSlot, "r4")
        this.ldSlot(src, "r5")
        this.e("  str r5, [r4, #" + (string)off + "]")
    }

    loadIdx(baseSlot: int, offSlot: int, dst: int, byte: bool): void {
        this.ldSlot(baseSlot, "r4")
        this.ldSlot(offSlot, "r5")
        this.e("  add r4, r4, r5")
        if byte {
            this.e("  ldrb r5, [r4]")
        } else {
            this.e("  ldr r5, [r4]")
        }
        this.stSlot(dst, "r5")
    }

    storeIdx(baseSlot: int, offSlot: int, src: int, byte: bool): void {
        this.ldSlot(baseSlot, "r4")
        this.ldSlot(offSlot, "r5")
        this.e("  add r4, r4, r5")
        this.ldSlot(src, "r6")
        if byte {
            this.e("  strb r6, [r4]")
        } else {
            this.e("  str r6, [r4]")
        }
    }

    addrOf(dst: int, off: int): void {
        var a = -off
        this.e("  movw r4, #" + (string)(a % 65536))
        if a > 65535 {
            this.e("  movt r4, #" + (string)(a / 65536))
        }
        this.e("  sub r4, r11, r4")
        this.stSlot(dst, "r4")
    }

    addrSym(dst: int, sym: string): void {
        this.e("  ldr r4, =" + sym)
        this.stSlot(dst, "r4")
    }

    ldSymD(dst: int, label: string): void {
        this.e("  ldr r4, =" + label)
        this.e("  vldr d0, [r4]")
        this.stSlotD(dst, "d0")
    }

    sText(): void {
        this.e("  .text")
    }

    sRo(): void {
        if this.os == "darwin" {
            this.e("  .section __TEXT,__const")
        } else {
            this.e("  .section .rodata")
        }
    }

    sData(): void {
        if this.os == "darwin" {
            this.e("  .section __DATA,__data")
        } else {
            this.e("  .section .data")
        }
    }

    emitWord(v: string): void {
        this.e("  .long " + v)
    }

    emitDbl(label: string, text: string): void {
        this.e("  .align 3")
        this.e(label + ":")
        this.e("  .double " + text)
    }

    emitStr(label: string, s: string): void {
        this.e(label + ":")
        this.e("  .asciz \"" + s + "\"")
    }

    alignTo(n: int): void {
        this.e("  .p2align " + (string)n)
    }
}

// ===========================================================================
// riscv64（LP64）：a0-a7 传参，a0 返回，s0 帧，ra 链接寄存器
// ===========================================================================
class RiscvBackend implements AsmBackend {
    var os: string = "linux"
    var out: Array<string>

    init(os: string, out: Array<string>) {
        this.os = os
        this.out = out
    }

    arch(): string {
        return "riscv"
    }

    wordSize(): int {
        return 8
    }

    headerSize(): int {
        return 24
    }

    e(line: string): void {
        this.out.add(line)
    }

    slotAddr(off: int, reg: string): void {
        if off >= -2048 {
            this.e("  addi " + reg + ", s0, " + (string)off)
            return
        }
        this.e("  li " + reg + ", " + (string)off)
        this.e("  add " + reg + ", s0, " + reg)
    }

    ldSlot(off: int, reg: string): void {
        this.slotAddr(off, "t6")
        this.e("  ld " + reg + ", 0(t6)")
    }

    stSlot(off: int, reg: string): void {
        this.slotAddr(off, "t6")
        this.e("  sd " + reg + ", 0(t6)")
    }

    ldSlotD(off: int, f: string): void {
        this.slotAddr(off, "t6")
        this.e("  fld " + f + ", 0(t6)")
    }

    stSlotD(off: int, f: string): void {
        this.slotAddr(off, "t6")
        this.e("  fsd " + f + ", 0(t6)")
    }

    prologue(frame: int): void {
        this.e("  addi sp, sp, -" + (string)frame)
        this.e("  sd ra, " + (string)(frame - 8) + "(sp)")
        this.e("  sd s0, " + (string)(frame - 16) + "(sp)")
        this.e("  addi s0, sp, " + (string)frame)
    }

    epilogue(): void {
        this.e("  addi sp, s0, 0")
        this.e("  ld ra, -8(sp)")
        this.e("  ld s0, -16(sp)")
        this.e("  ret")
    }

    spillArg(pos: int, off: int, isFloat: bool): void {
        if isFloat {
            if pos < 8 {
                this.stSlotD(off, "fa" + (string)pos)
            } else {
                this.e("  fld fa0, " + (string)(8 * (pos - 8)) + "(s0)")
                this.stSlotD(off, "fa0")
            }
            return
        }
        if pos < 8 {
            this.stSlot(off, "a" + (string)pos)
        } else {
            this.e("  ld t0, " + (string)(8 * (pos - 8)) + "(s0)")
            this.stSlot(off, "t0")
        }
    }

    loadStackArg(pos: int, off: int): void {
        this.e("  ld t0, " + (string)(8 * (pos - 8)) + "(s0)")
        this.stSlot(off, "t0")
    }

    copyW(src: int, dst: int): void {
        this.ldSlot(src, "t0")
        this.stSlot(dst, "t0")
    }

    copyD(src: int, dst: int): void {
        this.ldSlotD(src, "fa0")
        this.stSlotD(dst, "fa0")
    }

    immW(dst: int, v: int): void {
        this.e("  li t0, " + (string)v)
        this.stSlot(dst, "t0")
    }

    constD(dst: int, label: string): void {
        this.e("  la t0, " + label)
        this.e("  fld fa0, 0(t0)")
        this.stSlotD(dst, "fa0")
    }

    arithW(op: string, a: int, b: int, dst: int): void {
        this.ldSlot(a, "t0")
        this.ldSlot(b, "t1")
        if op == "+" {
            this.e("  add t0, t0, t1")
        } else if op == "-" {
            this.e("  sub t0, t0, t1")
        } else if op == "*" {
            this.e("  mul t0, t0, t1")
        } else if op == "&" {
            this.e("  and t0, t0, t1")
        } else if op == "|" {
            this.e("  or t0, t0, t1")
        } else if op == "^" {
            this.e("  xor t0, t0, t1")
        } else if op == "<<" {
            this.e("  sll t0, t0, t1")
        } else if op == ">>" {
            this.e("  sra t0, t0, t1")
        }
        this.stSlot(dst, "t0")
    }

    arithD(op: string, a: int, b: int, dst: int): void {
        this.ldSlotD(a, "fa0")
        this.ldSlotD(b, "fa1")
        if op == "+" {
            this.e("  fadd.d fa0, fa0, fa1")
        } else if op == "-" {
            this.e("  fsub.d fa0, fa0, fa1")
        } else if op == "*" {
            this.e("  fmul.d fa0, fa0, fa1")
        } else {
            this.e("  fdiv.d fa0, fa0, fa1")
        }
        this.stSlotD(dst, "fa0")
    }

    divW(a: int, b: int, dst: int, rem: bool): void {
        this.ldSlot(a, "t0")
        this.ldSlot(b, "t1")
        if rem {
            this.e("  rem t0, t0, t1")
        } else {
            this.e("  div t0, t0, t1")
        }
        this.stSlot(dst, "t0")
    }

    negW(off: int): void {
        this.ldSlot(off, "t0")
        this.e("  neg t0, t0")
        this.stSlot(off, "t0")
    }

    notW(off: int): void {
        this.ldSlot(off, "t0")
        this.e("  not t0, t0")
        this.stSlot(off, "t0")
    }

    negD(off: int): void {
        this.ldSlotD(off, "fa0")
        this.e("  fsgnjn.d fa0, fa0, fa0")
        this.stSlotD(off, "fa0")
    }

    setCmpW(op: string, a: int, b: int, dst: int): void {
        this.ldSlot(a, "t0")
        this.ldSlot(b, "t1")
        if op == "<" {
            this.e("  slt t0, t0, t1")
        } else if op == ">" {
            this.e("  slt t0, t1, t0")
        } else if op == "<=" {
            this.e("  slt t0, t1, t0")
            this.e("  xori t0, t0, 1")
        } else if op == ">=" {
            this.e("  slt t0, t0, t1")
            this.e("  xori t0, t0, 1")
        } else if op == "==" {
            this.e("  xor t0, t0, t1")
            this.e("  seqz t0, t0")
        } else {
            this.e("  xor t0, t0, t1")
            this.e("  snez t0, t0")
        }
        this.stSlot(dst, "t0")
    }

    setCmpD(op: string, a: int, b: int, dst: int): void {
        this.ldSlotD(a, "fa0")
        this.ldSlotD(b, "fa1")
        if op == "==" {
            this.e("  feq.d t0, fa0, fa1")
        } else if op == "<" {
            this.e("  flt.d t0, fa0, fa1")
        } else if op == "<=" {
            this.e("  fle.d t0, fa0, fa1")
        } else if op == ">" {
            this.e("  flt.d t0, fa1, fa0")
        } else if op == ">=" {
            this.e("  fle.d t0, fa1, fa0")
        } else {
            this.e("  feq.d t0, fa0, fa1")
            this.e("  xori t0, t0, 1")
        }
        this.stSlot(dst, "t0")
    }

    jmp(l: string): void {
        this.e("  j " + l)
    }

    lbl(l: string): void {
        this.e(l + ":")
    }

    brZero(off: int, l: string): void {
        this.ldSlot(off, "t0")
        this.e("  beqz t0, " + l)
    }

    brNonZero(off: int, l: string): void {
        this.ldSlot(off, "t0")
        this.e("  bnez t0, " + l)
    }

    brCmpW(op: string, a: int, b: int, l: string): void {
        this.ldSlot(a, "t0")
        this.ldSlot(b, "t1")
        if op == "==" {
            this.e("  beq t0, t1, " + l)
        } else if op == "!=" {
            this.e("  bne t0, t1, " + l)
        } else if op == "<" {
            this.e("  blt t0, t1, " + l)
        } else if op == ">=" {
            this.e("  bge t0, t1, " + l)
        } else if op == ">" {
            this.e("  blt t1, t0, " + l)
        } else {
            this.e("  bge t1, t0, " + l)
        }
    }

    brCmpD(op: string, a: int, b: int, l: string): void {
        this.ldSlotD(a, "fa0")
        this.ldSlotD(b, "fa1")
        if op == "==" {
            this.e("  feq.d t0, fa0, fa1")
            this.e("  bnez t0, " + l)
        } else if op == "!=" {
            this.e("  feq.d t0, fa0, fa1")
            this.e("  beqz t0, " + l)
        } else if op == "<" {
            this.e("  flt.d t0, fa0, fa1")
            this.e("  bnez t0, " + l)
        } else if op == "<=" {
            this.e("  fle.d t0, fa0, fa1")
            this.e("  bnez t0, " + l)
        } else if op == ">" {
            this.e("  flt.d t0, fa1, fa0")
            this.e("  bnez t0, " + l)
        } else {
            this.e("  fle.d t0, fa1, fa0")
            this.e("  bnez t0, " + l)
        }
    }

    placeArgs(offs: Array<int>, floats: Array<bool>): void {
        var i = 0
        while i < offs.length {
            if i < floats.length && floats[i] {
                if i < 8 {
                    this.ldSlotD(offs[i], "fa" + (string)i)
                } else {
                    this.ldSlotD(offs[i], "fa0")
                    this.e("  fsd fa0, " + (string)(8 * (i - 8)) + "(sp)")
                }
            } else {
                if i < 8 {
                    this.ldSlot(offs[i], "a" + (string)i)
                } else {
                    this.ldSlot(offs[i], "t0")
                    this.e("  sd t0, " + (string)(8 * (i - 8)) + "(sp)")
                }
            }
            i += 1
        }
    }

    endArgs(): void {
    }

    /* C ABI 混合签名：沿用同一套位置约定（该目标未做独立计数） */
    placeArgsC(offs: Array<int>, floats: Array<bool>): void {
        this.placeArgs(offs, floats)
    }

    call(sym: string): void {
        this.e("  call " + sym)
    }

    vcallSlot(slot: int): void {
        this.e("  ld t0, 0(a0)")
        this.e("  ld t0, 0(t0)")
        this.e("  ld t0, " + (string)(8 * slot) + "(t0)")
        this.e("  jalr ra, 0(t0)")
    }

    callSlotOfTab(tabOff: int, slot: int): void {
        this.ldSlot(tabOff, "t0")
        this.e("  ld t0, " + (string)(8 * slot) + "(t0)")
        this.e("  jalr ra, 0(t0)")
    }

    takeRet(dst: int, isFloat: bool): void {
        if isFloat {
            this.stSlotD(dst, "fa0")
        } else {
            this.stSlot(dst, "a0")
        }
    }

    retVal(off: int, isFloat: bool): void {
        if isFloat {
            this.ldSlotD(off, "fa0")
        } else {
            this.ldSlot(off, "a0")
        }
    }

    sitof(intSlot: int, dblSlot: int): void {
        this.ldSlot(intSlot, "t0")
        this.e("  fcvt.d.l fa0, t0")
        this.stSlotD(dblSlot, "fa0")
    }

    ftoi(dblSlot: int, intSlot: int): void {
        this.ldSlotD(dblSlot, "fa0")
        this.e("  fcvt.l.d t0, fa0")
        this.stSlot(intSlot, "t0")
    }

    loadFld(baseSlot: int, off: int, dst: int): void {
        this.ldSlot(baseSlot, "t0")
        this.e("  ld t0, " + (string)off + "(t0)")
        this.stSlot(dst, "t0")
    }

    storeFld(baseSlot: int, off: int, src: int): void {
        this.ldSlot(baseSlot, "t0")
        this.ldSlot(src, "t1")
        this.e("  sd t1, " + (string)off + "(t0)")
    }

    loadIdx(baseSlot: int, offSlot: int, dst: int, byte: bool): void {
        this.ldSlot(baseSlot, "t0")
        this.ldSlot(offSlot, "t1")
        this.e("  add t0, t0, t1")
        if byte {
            this.e("  lbu t2, 0(t0)")
        } else {
            this.e("  ld t2, 0(t0)")
        }
        this.stSlot(dst, "t2")
    }

    storeIdx(baseSlot: int, offSlot: int, src: int, byte: bool): void {
        this.ldSlot(baseSlot, "t0")
        this.ldSlot(offSlot, "t1")
        this.e("  add t0, t0, t1")
        this.ldSlot(src, "t2")
        if byte {
            this.e("  sb t2, 0(t0)")
        } else {
            this.e("  sd t2, 0(t0)")
        }
    }

    addrOf(dst: int, off: int): void {
        this.slotAddr(off, "t0")
        this.stSlot(dst, "t0")
    }

    addrSym(dst: int, sym: string): void {
        this.e("  la t0, " + sym)
        this.stSlot(dst, "t0")
    }

    ldSymD(dst: int, label: string): void {
        this.e("  la t0, " + label)
        this.e("  fld fa0, 0(t0)")
        this.stSlotD(dst, "fa0")
    }

    sText(): void {
        this.e("  .text")
    }

    sRo(): void {
        if this.os == "darwin" {
            this.e("  .section __TEXT,__const")
        } else {
            this.e("  .section .rodata")
        }
    }

    sData(): void {
        if this.os == "darwin" {
            this.e("  .section __DATA,__data")
        } else {
            this.e("  .section .data")
        }
    }

    emitWord(v: string): void {
        this.e("  .quad " + v)
    }

    emitDbl(label: string, text: string): void {
        this.e("  .align 3")
        this.e(label + ":")
        this.e("  .double " + text)
    }

    emitStr(label: string, s: string): void {
        this.e(label + ":")
        this.e("  .asciz \"" + s + "\"")
    }

    alignTo(n: int): void {
        this.e("  .p2align " + (string)n)
    }
}

// ---------------------------------------------------------------------------
// 后端工厂：按架构 + 系统选择指令集实现
// ---------------------------------------------------------------------------
class BackendTable {
    create(arch: string, os: string, out: Array<string>): AsmBackend {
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
