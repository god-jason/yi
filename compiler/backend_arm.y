// ============================================================================
// YI 正式编译器 —— armv7（AAPCS + VFP） 指令后端
//
// 实现 AsmBackend 接口（见 backend.y）；每个架构一个文件，
// 便于单独阅读与验证。
// ============================================================================

class ArmBackend implements AsmBackend {
    var os: string = "linux"
    var out: Vector<string>
    var pushed: int = 0

    init(os: string, out: Vector<string>) {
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

    placeArgs(offs: Vector<int>, floats: Vector<bool>): void {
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
    placeArgsC(offs: Vector<int>, floats: Vector<bool>): void {
        this.placeArgs(offs, floats)
    }

    /* Linux 系统调用：r7=号，r0-r5 实参，svc #0 */
    syscall(offs: Vector<int>): void {
        if offs.length > 0 {
            this.ldSlot(offs[0], "r7")
        }
        var i = 1
        while i < offs.length && i <= 6 {
            this.ldSlot(offs[i], "r" + (string)(i - 1))
            i += 1
        }
        this.e("  svc #0")
    }

    call(sym: string): void {
        this.e("  bl " + sym)
    }

    callPtr(off: int): void {
        this.ldSlot(off, "r12")
        this.e("  blx r12")
    }

    /* 异常展开：r12 = handler 帧，[+8] 保存的 fp，[+16] 目标地址 */
    unwindJump(frame: int): void {
        this.ldSlot(frame, "r12")
        this.e("  ldr r3, [r12, #8]")
        this.e("  mov fp, r3")
        this.e("  ldr r3, [r12, #16]")
        this.e("  bx r3")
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

    /* 按自然宽度读（1/2/4 字节）：逐字节取出后左移相加，有符号再算术右移回扩 */
    loadFldN(baseSlot: int, off: int, dst: int, w: int, sgn: bool): void {
        this.ldSlot(baseSlot, "r4")
        this.e("  mov r6, #0")
        if w > 1 {
            this.e("  mov r7, #8")
        }
        var i = 0
        while i < w {
            this.e("  ldrb r5, [r4, #" + (string)(off + i) + "]")
            var s = 0
            while s < i {
                this.e("  lsl r5, r5, r7")
                s += 1
            }
            this.e("  add r6, r6, r5")
            i += 1
        }
        if sgn {
            var sh = 32 - w * 8
            this.e("  mov r7, #" + (string)sh)
            this.e("  lsl r6, r6, r7")
            this.e("  asr r6, r6, r7")
        }
        this.stSlot(dst, "r6")
    }

    /* 按自然宽度写：逐字节 strb（低字节在前） */
    storeFldN(baseSlot: int, off: int, src: int, w: int): void {
        this.ldSlot(baseSlot, "r4")
        this.ldSlot(src, "r6")
        this.e("  strb r6, [r4, #" + (string)off + "]")
        if w > 1 {
            this.e("  mov r7, #8")
            var i = 1
            while i < w {
                this.e("  lsr r6, r6, r7")
                this.e("  strb r6, [r4, #" + (string)(off + i) + "]")
                i += 1
            }
        }
    }

    /* 容器元素寻址：越界跳到 lbad，否则 dst = data + idx*stride */
    elemAddr(coll: int, idx: int, stride: int, dst: int, lbad: string): void {
        this.ldSlot(coll, "r4")
        this.ldSlot(idx, "r5")
        this.e("  ldr r6, [r4, #32]")
        this.e("  cmp r5, r6")
        this.e("  bhs " + lbad)
        this.e("  movw r6, #" + (string)stride)
        this.e("  mul r5, r5, r6")
        this.e("  ldr r4, [r4, #48]")
        this.e("  add r5, r4, r5")
        this.stSlot(dst, "r5")
    }

    /* 原生数组元素寻址：元素宽度取对象头 ESz(56) */
    elemAddrN(coll: int, idx: int, dst: int, lbad: string): void {
        this.ldSlot(coll, "r4")
        this.ldSlot(idx, "r5")
        this.e("  ldr r6, [r4, #32]")
        this.e("  cmp r5, r6")
        this.e("  bhs " + lbad)
        this.e("  ldr r6, [r4, #56]")
        this.e("  mul r5, r5, r6")
        this.e("  ldr r4, [r4, #48]")
        this.e("  add r5, r4, r5")
        this.stSlot(dst, "r5")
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
