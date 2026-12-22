// ============================================================================
// YI 正式编译器 —— riscv64（LP64） 指令后端
//
// 实现 AsmBackend 接口（见 backend.y）；每个架构一个文件，
// 便于单独阅读与验证。
// ============================================================================

class RiscvBackend implements AsmBackend {
    var os: string = "linux"
    var out: Vector<string>

    init(os: string, out: Vector<string>) {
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

    placeArgs(offs: Vector<int>, floats: Vector<bool>): void {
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
    placeArgsC(offs: Vector<int>, floats: Vector<bool>): void {
        this.placeArgs(offs, floats)
    }

    /* Linux 系统调用：a7=号，a0-a5 实参，ecall */
    syscall(offs: Vector<int>): void {
        if offs.length > 0 {
            this.ldSlot(offs[0], "a7")
        }
        var i = 1
        while i < offs.length && i <= 6 {
            this.ldSlot(offs[i], "a" + (string)(i - 1))
            i += 1
        }
        this.e("  ecall")
    }

    call(sym: string): void {
        this.e("  call " + sym)
    }

    callPtr(off: int): void {
        this.ldSlot(off, "t0")
        this.e("  jalr ra, t0, 0")
    }

    /* 异常展开：t0 = handler 帧，[+8] 保存的 s0，[+16] 目标地址 */
    unwindJump(frame: int): void {
        this.ldSlot(frame, "t0")
        this.e("  ld t1, 8(t0)")
        this.e("  mv s0, t1")
        this.e("  ld t1, 16(t0)")
        this.e("  jr t1")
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

    /* 按自然宽度读（1/2/4 字节）：逐字节取出后左移相加，有符号再算术右移回扩 */
    loadFldN(baseSlot: int, off: int, dst: int, w: int, sgn: bool): void {
        this.ldSlot(baseSlot, "t0")
        this.e("  li t2, 0")
        if w > 1 {
            this.e("  li t3, 8")
        }
        var i = 0
        while i < w {
            this.e("  lbu t1, " + (string)(off + i) + "(t0)")
            var s = 0
            while s < i {
                this.e("  sll t1, t1, t3")
                s += 1
            }
            this.e("  add t2, t2, t1")
            i += 1
        }
        if sgn {
            var sh = 64 - w * 8
            this.e("  li t3, " + (string)sh)
            this.e("  sll t2, t2, t3")
            this.e("  sra t2, t2, t3")
        }
        this.stSlot(dst, "t2")
    }

    /* 按自然宽度写：逐字节 sb（低字节在前，逻辑右移保证负数高位不被符号污染） */
    storeFldN(baseSlot: int, off: int, src: int, w: int): void {
        this.ldSlot(baseSlot, "t0")
        this.ldSlot(src, "t2")
        this.e("  sb t2, " + (string)off + "(t0)")
        if w > 1 {
            this.e("  li t3, 8")
            var i = 1
            while i < w {
                this.e("  srl t2, t2, t3")
                this.e("  sb t2, " + (string)(off + i) + "(t0)")
                i += 1
            }
        }
    }

    /* 容器元素寻址：越界跳到 lbad，否则 dst = data + idx*stride */
    elemAddr(coll: int, idx: int, stride: int, dst: int, lbad: string): void {
        this.ldSlot(coll, "t0")
        this.ldSlot(idx, "t1")
        this.e("  ld t2, 32(t0)")
        this.e("  bgeu t1, t2, " + lbad)
        this.e("  li t2, " + (string)stride)
        this.e("  mul t1, t1, t2")
        this.e("  ld t0, 48(t0)")
        this.e("  add t1, t0, t1")
        this.stSlot(dst, "t1")
    }

    /* 原生数组元素寻址：元素宽度取对象头 ESz(56) */
    elemAddrN(coll: int, idx: int, dst: int, lbad: string): void {
        this.ldSlot(coll, "t0")
        this.ldSlot(idx, "t1")
        this.e("  ld t2, 32(t0)")
        this.e("  bgeu t1, t2, " + lbad)
        this.e("  ld t2, 56(t0)")
        this.e("  mul t1, t1, t2")
        this.e("  ld t0, 48(t0)")
        this.e("  add t1, t0, t1")
        this.stSlot(dst, "t1")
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
