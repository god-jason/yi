// ============================================================================
// YI 正式编译器 —— x86-32（i386 cdecl） 指令后端
//
// 实现 AsmBackend 接口（见 backend.y）；每个架构一个文件，
// 便于单独阅读与验证。
// ============================================================================

class X86Backend implements AsmBackend {
    var pushed: int = 0
    var os: string = "windows"
    var out: Vector<string>

    init(os: string, out: Vector<string>) {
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
        /* 大栈帧逐页触碰，避免跨过系统栈保护页 */
        var pages = frame / 4096
        var i = 0
        while i < pages {
            this.e("  subl $4096, %esp")
            this.e("  movl %eax, (%esp)")
            i += 1
        }
        var rem = frame - pages * 4096
        if rem > 0 {
            this.e("  subl $" + (string)rem + ", %esp")
        }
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
    placeArgs(offs: Vector<int>, floats: Vector<bool>): void {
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
    placeArgsC(offs: Vector<int>, floats: Vector<bool>): void {
        this.placeArgs(offs, floats)
    }

    /* Linux 系统调用（int 0x80）：eax=号，ebx/ecx/edx/esi/edi/ebp 依次 */
    syscall(offs: Vector<int>): void {
        if offs.length > 0 {
            this.e("  movl " + (string)offs[0] + "(%ebp), %eax")
        }
        if offs.length > 1 {
            this.e("  movl " + (string)offs[1] + "(%ebp), %ebx")
        }
        if offs.length > 2 {
            this.e("  movl " + (string)offs[2] + "(%ebp), %ecx")
        }
        if offs.length > 3 {
            this.e("  movl " + (string)offs[3] + "(%ebp), %edx")
        }
        if offs.length > 4 {
            this.e("  movl " + (string)offs[4] + "(%ebp), %esi")
        }
        if offs.length > 5 {
            this.e("  movl " + (string)offs[5] + "(%ebp), %edi")
        }
        /* 第 7 个实参（ebp）不能用：ebp 是帧指针，x86-32 只支持 6 个系统调用实参 */
        this.e("  int $0x80")
    }

    call(sym: string): void {
        this.e("  call " + sym)
    }

    callPtr(off: int): void {
        this.e("  movl " + (string)off + "(%ebp), %eax")
        this.e("  call *%eax")
    }

    /* 异常展开：%eax = handler 帧，[+8] 保存的 ebp，[+16] 目标地址 */
    unwindJump(frame: int): void {
        this.e("  movl " + (string)frame + "(%ebp), %eax")
        this.e("  movl 8(%eax), %ebp")
        this.e("  movl 16(%eax), %ecx")
        this.e("  jmp *%ecx")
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

    /* 按自然宽度读：1/2 字节扩展成 32 位槽值，4 字节直接 movl */
    loadFldN(baseSlot: int, off: int, dst: int, w: int, sgn: bool): void {
        this.e("  movl " + (string)baseSlot + "(%ebp), %eax")
        if w == 1 {
            if sgn {
                this.e("  movsbl " + (string)off + "(%eax), %edx")
            } else {
                this.e("  movzbl " + (string)off + "(%eax), %edx")
            }
        } else if w == 2 {
            if sgn {
                this.e("  movswl " + (string)off + "(%eax), %edx")
            } else {
                this.e("  movzwl " + (string)off + "(%eax), %edx")
            }
        } else {
            this.e("  movl " + (string)off + "(%eax), %edx")
        }
        this.e("  movl %edx, " + (string)dst + "(%ebp)")
    }

    /* 按自然宽度写：只写低 1/2/4 字节 */
    storeFldN(baseSlot: int, off: int, src: int, w: int): void {
        this.e("  movl " + (string)baseSlot + "(%ebp), %eax")
        this.e("  movl " + (string)src + "(%ebp), %edx")
        if w == 1 {
            this.e("  movb %dl, " + (string)off + "(%eax)")
        } else if w == 2 {
            this.e("  movw %dx, " + (string)off + "(%eax)")
        } else {
            this.e("  movl %edx, " + (string)off + "(%eax)")
        }
    }

    /* 容器元素寻址：越界跳到 lbad，否则 dst = data + idx*16 */
    /* 容器元素寻址：越界跳到 lbad，否则 dst = data + idx*stride */
    elemAddr(coll: int, idx: int, stride: int, dst: int, lbad: string): void {
        this.e("  movl " + (string)coll + "(%ebp), %eax")
        this.e("  movl " + (string)idx + "(%ebp), %ecx")
        this.e("  movl 32(%eax), %edx")
        this.e("  cmpl %edx, %ecx")
        this.e("  jae " + lbad)
        this.e("  movl $" + (string)stride + ", %edx")
        this.e("  imull %edx, %ecx")
        this.e("  movl 48(%eax), %edx")
        this.e("  addl %edx, %ecx")
        this.e("  movl %ecx, " + (string)dst + "(%ebp)")
    }

    /* 原生数组元素寻址：元素宽度取对象头 ESz(56) */
    elemAddrN(coll: int, idx: int, dst: int, lbad: string): void {
        this.e("  movl " + (string)coll + "(%ebp), %eax")
        this.e("  movl " + (string)idx + "(%ebp), %ecx")
        this.e("  movl 32(%eax), %edx")
        this.e("  cmpl %edx, %ecx")
        this.e("  jae " + lbad)
        this.e("  movl 56(%eax), %edx")
        this.e("  imull %edx, %ecx")
        this.e("  movl 48(%eax), %edx")
        this.e("  addl %edx, %ecx")
        this.e("  movl %ecx, " + (string)dst + "(%ebp)")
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
