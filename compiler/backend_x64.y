// ============================================================================
// YI 正式编译器 —— x86-64（Win64 / SysV） 指令后端
//
// 实现 AsmBackend 接口（见 backend.y）；每个架构一个文件，
// 便于单独阅读与验证。
// ============================================================================

// ===========================================================================
// x86-64（Win64 / SysV）：整数 rcx/rdx/r8/r9，浮点 xmm0-3，其余入栈
// ===========================================================================
class X64Backend implements AsmBackend {
    var win: bool = true
    var os: string = "windows"
    var out: Array<string>
    /* SysV 形参计数器（prologue 中清零）：整数/浮点/栈各自独立 */
    var ic: int = 0
    var fc: int = 0
    var sc: int = 0

    init(os: string, out: Array<string>) {
        this.os = os
        this.win = os == "windows"
        this.out = out
        this.ic = 0
        this.fc = 0
        this.sc = 0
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
        this.ic = 0
        this.fc = 0
        this.sc = 0
        this.e("  pushq %rbp")
        this.e("  movq %rsp, %rbp")
        /* 大栈帧逐页触碰：Windows 只按页提交栈，一次性跨过多页会跳过保护页，
         * 访问未提交页导致崩溃（相当于手写 __chkstk） */
        var pages = frame / 4096
        var i = 0
        while i < pages {
            this.e("  subq $4096, %rsp")
            this.e("  movq %rax, (%rsp)")
            i += 1
        }
        var rem = frame - pages * 4096
        if rem > 0 {
            this.e("  subq $" + (string)rem + ", %rsp")
        } else if frame <= 0 {
            this.e("  subq $0, %rsp")
        }
    }

    epilogue(): void {
        this.e("  leave")
        this.e("  ret")
    }

    /* 被调者：把第 pos 个形参落到槽 off */
    spillArg(pos: int, off: int, isFloat: bool): void {
        if !this.win {
            /* SysV：整数 6 个寄存器、浮点 8 个寄存器，其余顺序入栈（[rbp+16] 起） */
            if isFloat {
                if this.fc < 8 {
                    this.e("  movsd %xmm" + (string)this.fc + ", " + (string)off + "(%rbp)")
                    this.fc += 1
                } else {
                    this.e("  movq " + (string)(16 + 8 * this.sc) + "(%rbp), %rax")
                    this.e("  movq %rax, " + (string)off + "(%rbp)")
                    this.sc += 1
                }
                return
            }
            if this.ic < 6 {
                this.e("  movq " + this.argReg(this.ic) + ", " + (string)off + "(%rbp)")
                this.ic += 1
            } else {
                this.e("  movq " + (string)(16 + 8 * this.sc) + "(%rbp), %rax")
                this.e("  movq %rax, " + (string)off + "(%rbp)")
                this.sc += 1
            }
            return
        }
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
        var base = 48 + 8 * (pos - 4)
        if !this.win {
            base = 16 + 8 * (pos - 6)
        }
        this.e("  movq " + (string)base + "(%rbp), %rax")
        this.e("  movq %rax, " + (string)off + "(%rbp)")
    }

    argReg(i: int): string {
        if !this.win {
            /* SysV：rdi rsi rdx rcx r8 r9 */
            if i == 0 {
                return "%rdi"
            }
            if i == 1 {
                return "%rsi"
            }
            if i == 2 {
                return "%rdx"
            }
            if i == 3 {
                return "%rcx"
            }
            if i == 4 {
                return "%r8"
            }
            return "%r9"
        }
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

    /* 栈实参起始偏移：Win64 有 32 字节影子空间，SysV 从 0 开始 */
    stackBase(): int {
        if this.win {
            return 32
        }
        return 0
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
        if !this.win {
            /* SysV：整数与浮点各自计数（6 / 8），超出按顺序入栈 */
            var ic2 = 0
            var fc2 = 0
            var sc2 = 0
            var k = 0
            while k < offs.length {
                var isF = k < floats.length && floats[k]
                if isF {
                    if fc2 < 8 {
                        this.e("  movsd " + (string)offs[k] + "(%rbp), %xmm" + (string)fc2)
                    } else {
                        this.e("  movsd " + (string)offs[k] + "(%rbp), %xmm15")
                        this.e("  movsd %xmm15, " + (string)(8 * sc2) + "(%rsp)")
                        sc2 += 1
                    }
                    fc2 += 1
                } else {
                    if ic2 < 6 {
                        this.e("  movq " + (string)offs[k] + "(%rbp), " + this.argReg(ic2))
                    } else {
                        this.e("  movq " + (string)offs[k] + "(%rbp), %rax")
                        this.e("  movq %rax, " + (string)(8 * sc2) + "(%rsp)")
                        sc2 += 1
                    }
                    ic2 += 1
                }
                k += 1
            }
            return
        }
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

    /* C ABI：整数与浮点寄存器各自独立计数；栈上按参数顺序
     * Win64 = 4/4 寄存器 + 32 字节影子空间；SysV = 6/8 寄存器，栈从 0 开始 */
    placeArgsC(offs: Array<int>, floats: Array<bool>): void {
        var ic = 0
        var fc = 0
        var sc = 0
        var intMax = 4
        var fltMax = 4
        var base = 32
        if !this.win {
            intMax = 6
            fltMax = 8
            base = 0
        }
        var i = 0
        while i < offs.length {
            var isFloat = false
            if i < floats.length {
                isFloat = floats[i]
            }
            if isFloat {
                if fc < fltMax {
                    this.e("  movsd " + (string)offs[i] + "(%rbp), %xmm" + (string)fc)
                } else {
                    this.e("  movsd " + (string)offs[i] + "(%rbp), %xmm15")
                    this.e("  movsd %xmm15, " + (string)(base + 8 * sc) + "(%rsp)")
                    sc += 1
                }
                fc += 1
            } else {
                if ic < intMax {
                    this.e("  movq " + (string)offs[i] + "(%rbp), " + this.argReg(ic))
                } else {
                    this.e("  movq " + (string)offs[i] + "(%rbp), %rax")
                    this.e("  movq %rax, " + (string)(base + 8 * sc) + "(%rsp)")
                    sc += 1
                }
                ic += 1
            }
            i += 1
        }
    }

    /* 系统调用：rax=号，随后按 ABI 放实参（Linux 用 rdi/rsi/rdx/r10/r8/r9），syscall 返回 rax */
    syscall(offs: Array<int>): void {
        var i = 0
        while i < offs.length && i < 7 {
            this.e("  movq " + (string)offs[i] + "(%rbp), " + this.sysReg(i))
            i += 1
        }
        this.e("  syscall")
    }

    sysReg(i: int): string {
        if i == 0 {
            return "%rax"
        }
        if i == 1 {
            return "%rdi"
        }
        if i == 2 {
            return "%rsi"
        }
        if i == 3 {
            return "%rdx"
        }
        if i == 4 {
            return "%r10"
        }
        if i == 5 {
            return "%r8"
        }
        return "%r9"
    }

    call(sym: string): void {
        this.e("  call " + sym)
    }

    callPtr(off: int): void {
        this.e("  movq " + (string)off + "(%rbp), %rax")
        this.e("  call *%rax")
    }

    /* 异常展开：%rax = handler 帧，[+8] 保存的 rbp，[+16] 目标地址 */
    unwindJump(frame: int): void {
        this.e("  movq " + (string)frame + "(%rbp), %rax")
        this.e("  movq 8(%rax), %rbp")
        this.e("  jmp *16(%rax)")
    }

    vcallSlot(slot: int): void {
        this.e("  movq (" + this.argReg(0) + "), %rax")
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
