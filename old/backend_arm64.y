// ============================================================================
// YI 正式编译器 —— arm64（AArch64 / AAPCS64） 指令后端
//
// 实现 AsmBackend 接口（见 backend.y）；每个架构一个文件，
// 便于单独阅读与验证。
// ============================================================================

class Arm64Backend implements AsmBackend {
    var os: string = "windows"
    var out: Vector<string>

    init(os: string, out: Vector<string>) {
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

    placeArgs(offs: Vector<int>, floats: Vector<bool>): void {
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
    placeArgsC(offs: Vector<int>, floats: Vector<bool>): void {
        this.placeArgs(offs, floats)
    }

    /* Linux 系统调用：x8=号，x0-x5 实参，svc #0 */
    syscall(offs: Vector<int>): void {
        if offs.length > 0 {
            this.ldSlot(offs[0], "x8")
        }
        var i = 1
        while i < offs.length && i <= 6 {
            this.ldSlot(offs[i], "x" + (string)(i - 1))
            i += 1
        }
        this.e("  svc #0")
    }

    call(sym: string): void {
        this.e("  bl " + sym)
    }

    callPtr(off: int): void {
        this.ldSlot(off, "x9")
        this.e("  blr x9")
    }

    /* 异常展开：x9 = handler 帧，[+8] 保存的 x29，[+16] 目标地址 */
    unwindJump(frame: int): void {
        this.ldSlot(frame, "x9")
        this.e("  ldr x10, [x9, #8]")
        this.e("  mov x29, x10")
        this.e("  ldr x10, [x9, #16]")
        this.e("  br x10")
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

    /* 按自然宽度读（1/2/4 字节）：逐字节取出后左移相加，有符号再算术右移回扩。
     * 只用 ldrb/lsl/add/asr 这些已有指令，不依赖半字/整字访存与对齐。 */
    loadFldN(baseSlot: int, off: int, dst: int, w: int, sgn: bool): void {
        this.ldSlot(baseSlot, "x10")
        this.e("  mov x9, #0")
        if w > 1 {
            this.e("  mov x12, #8")
        }
        var i = 0
        while i < w {
            this.e("  ldrb w11, [x10, #" + (string)(off + i) + "]")
            var s = 0
            while s < i {
                this.e("  lsl x11, x11, x12")
                s += 1
            }
            this.e("  add x9, x9, x11")
            i += 1
        }
        if sgn {
            var sh = 64 - w * 8
            this.e("  mov x12, #" + (string)sh)
            this.e("  lsl x9, x9, x12")
            this.e("  asr x9, x9, x12")
        }
        this.stSlot(dst, "x9")
    }

    /* 按自然宽度写：逐字节 strb（低字节在前） */
    storeFldN(baseSlot: int, off: int, src: int, w: int): void {
        this.ldSlot(baseSlot, "x10")
        this.ldSlot(src, "x9")
        this.e("  strb w9, [x10, #" + (string)off + "]")
        if w > 1 {
            this.e("  mov x12, #8")
            var i = 1
            while i < w {
                this.e("  lsr x9, x9, x12")
                this.e("  strb w9, [x10, #" + (string)(off + i) + "]")
                i += 1
            }
        }
    }

    /* 容器元素寻址：越界跳到 lbad，否则 dst = data + idx*stride */
    elemAddr(coll: int, idx: int, stride: int, dst: int, lbad: string): void {
        this.ldSlot(coll, "x10")
        this.ldSlot(idx, "x9")
        this.e("  ldr x11, [x10, #32]")
        this.e("  cmp x9, x11")
        this.e("  b.hs " + lbad)
        this.e("  mov x11, #" + (string)stride)
        this.e("  mul x9, x9, x11")
        this.e("  ldr x10, [x10, #48]")
        this.e("  add x9, x10, x9")
        this.stSlot(dst, "x9")
    }

    /* 原生数组元素寻址：元素宽度取对象头 ESz(56) */
    elemAddrN(coll: int, idx: int, dst: int, lbad: string): void {
        this.ldSlot(coll, "x10")
        this.ldSlot(idx, "x9")
        this.e("  ldr x11, [x10, #32]")
        this.e("  cmp x9, x11")
        this.e("  b.hs " + lbad)
        this.e("  ldr x11, [x10, #56]")
        this.e("  mul x9, x9, x11")
        this.e("  ldr x10, [x10, #48]")
        this.e("  add x9, x10, x9")
        this.stSlot(dst, "x9")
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
