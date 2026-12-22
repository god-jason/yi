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
    var out: Vector<string>
    /* SysV 形参计数器（prologue 中清零）：整数/浮点/栈各自独立 */
    var ic: int = 0
    var fc: int = 0
    var sc: int = 0
    /* ---------------- 局部寄存器缓存（栈槽 → 寄存器） ----------------
     * 上层代码生成把每个值都放在 8 字节栈槽里，一条简单表达式也会产生大量
     * "写栈 → 立刻读回"的往返。这里在指令选择层维护一张 槽→寄存器 的映射：
     *   * 写入槽的值先留在寄存器里（脏标记），随后读同一个槽直接命中；
     *   * 寄存器全忙时按 FIFO 淘汰最早的一条并写回栈槽 —— 每个值都有栈槽
     *     这个"家"，因此任意时刻丢弃缓存只损失性能，不改变语义；
     *   * 标签（合并点）、跳转、调用、取地址处全部落栈并清空缓存，
     *     所以缓存只在一个基本块内有效，用到的都是调用者保存寄存器。 */
    var c_slots: Vector<int>
    var c_regs: Vector<string>
    var c_dirty: Vector<bool>
    /* 地址被取过的槽：可能被指针改写，永不进缓存 */
    var c_addr: Vector<int>
    var c_pool: Vector<string>

    init(os: string, out: Vector<string>) {
        this.os = os
        this.win = os == "windows"
        this.out = out
        this.ic = 0
        this.fc = 0
        this.sc = 0
        this.c_slots = []
        this.c_regs = []
        this.c_dirty = []
        this.c_addr = []
        this.c_pool = ["%rax", "%rcx", "%rdx", "%r8", "%r9", "%r10", "%r11"]
    }

    arch(): string {
        return "x64"
    }

    /* ------------------------------------------------ 寄存器缓存内部操作 */

    cClearMaps(): void {
        this.c_slots = []
        this.c_regs = []
        this.c_dirty = []
    }

    cReset(): void {
        this.cClearMaps()
        this.c_addr = []
    }

    cFind(slot: int): int {
        var i = 0
        while i < this.c_slots.length {
            if this.c_slots[i] == slot {
                return i
            }
            i += 1
        }
        return -1
    }

    cAddrHas(slot: int): bool {
        var i = 0
        while i < this.c_addr.length {
            if this.c_addr[i] == slot {
                return true
            }
            i += 1
        }
        return false
    }

    cMarkAddr(slot: int): void {
        if !this.cAddrHas(slot) {
            this.c_addr.add(slot)
        }
    }

    cBusy(reg: string): int {
        var i = 0
        while i < this.c_slots.length {
            if this.c_regs[i] == reg {
                return i
            }
            i += 1
        }
        return -1
    }

    /* 第 i 条缓存若是脏的，写回它的栈槽 */
    cStoreAt(i: int): void {
        if i < 0 || i >= this.c_slots.length {
            return
        }
        if this.c_dirty[i] {
            this.e("  movq " + this.c_regs[i] + ", " + (string)this.c_slots[i] + "(%rbp)")
            this.c_dirty[i] = false
        }
    }

    cRemoveAt(i: int): void {
        this.c_slots.remove(i)
        this.c_regs.remove(i)
        this.c_dirty.remove(i)
    }

    /* 确保某个槽的栈槽是最新的（之后按内存操作数使用它） */
    cDrop(slot: int): void {
        var i = this.cFind(slot)
        if i < 0 {
            return
        }
        this.cStoreAt(i)
        this.cRemoveAt(i)
    }

    /* 让占用该寄存器的槽落栈并解绑（寄存器内容即将被覆盖） */
    cEvict(reg: string): void {
        var i = 0
        while i < this.c_slots.length {
            if this.c_regs[i] == reg {
                this.cStoreAt(i)
                this.cRemoveAt(i)
            } else {
                i += 1
            }
        }
    }

    /* 取一个可用寄存器：优先空闲；全忙时淘汰最早的一条缓存 */
    cAlloc(avoid: string): string {
        return this.cAlloc2(avoid, "")
    }

    /* 同上，但一次避开两个寄存器（字节写要同时避开 base 与 %rdx） */
    cAlloc2(avoid1: string, avoid2: string): string {
        var i = 0
        while i < this.c_pool.length {
            var r = this.c_pool[i]
            if r != avoid1 && r != avoid2 && this.cBusy(r) < 0 {
                return r
            }
            i += 1
        }
        var j = 0
        while j < this.c_slots.length {
            if this.c_regs[j] != avoid1 && this.c_regs[j] != avoid2 {
                var v = this.c_regs[j]
                this.cStoreAt(j)
                this.cRemoveAt(j)
                return v
            }
            j += 1
        }
        return "%rax"
    }

    /* 把槽的值放进寄存器并返回寄存器名（命中缓存则不产生指令） */
    cRead(slot: int, avoid: string): string {
        return this.cRead2(slot, avoid, "")
    }

    /* 同上，但一次避开两个寄存器 */
    cRead2(slot: int, avoid1: string, avoid2: string): string {
        var i = this.cFind(slot)
        if i >= 0 {
            if this.c_regs[i] != avoid1 && this.c_regs[i] != avoid2 {
                return this.c_regs[i]
            }
            /* 必须搬家（例如移位计数要求放在 %cl）。
             * 注意：cAlloc 可能淘汰别的缓存项，下标会变，先记下旧寄存器。 */
            var old = this.c_regs[i]
            var nr = this.cAlloc2(avoid1, avoid2)
            var j = this.cFind(slot)
            if j >= 0 {
                this.c_regs[j] = nr
            }
            this.e("  movq " + old + ", " + nr)
            return nr
        }
        var r = this.cAlloc2(avoid1, avoid2)
        this.e("  movq " + (string)slot + "(%rbp), " + r)
        if !this.cAddrHas(slot) {
            this.c_slots.add(slot)
            this.c_regs.add(r)
            this.c_dirty.add(false)
        }
        return r
    }

    /* 把寄存器 reg 里的新值绑定给槽 slot（脏标记等它落栈） */
    cBind(slot: int, reg: string): void {
        var i = this.cFind(slot)
        if i >= 0 {
            if this.c_regs[i] == reg {
                this.c_dirty[i] = true
                return
            }
            this.cStoreAt(i)
            this.cRemoveAt(i)
        }
        if this.cAddrHas(slot) {
            /* 地址被取过的槽不进缓存，直接写回 */
            this.e("  movq " + reg + ", " + (string)slot + "(%rbp)")
            return
        }
        this.cEvict(reg)
        this.c_slots.add(slot)
        this.c_regs.add(reg)
        this.c_dirty.add(true)
    }

    /* 写穿绑定：立即落栈并记干净映射（用于常量） */
    cBindStore(slot: int, reg: string): void {
        this.cDrop(slot)
        this.e("  movq " + reg + ", " + (string)slot + "(%rbp)")
        if this.cAddrHas(slot) {
            return
        }
        this.cEvict(reg)
        this.c_slots.add(slot)
        this.c_regs.add(reg)
        this.c_dirty.add(false)
    }

    /* 全部落栈并清空映射（控制流汇合点 / 调用点） */
    cFlush(): void {
        var i = 0
        while i < this.c_slots.length {
            this.cStoreAt(i)
            i += 1
        }
        this.cClearMaps()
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
        this.cReset()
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
        }
    }

    epilogue(): void {
        this.cFlush()
        this.e("  leave")
        this.e("  ret")
    }

    /* 被调者：把第 pos 个形参落到槽 off */
    spillArg(pos: int, off: int, isFloat: bool): void {
        /* 栈上形参要借 %rax 中转：先把这个寄存器上的缓存项落栈，
         * 否则 %rax 里寄存的槽值会被形参覆盖掉 */
        this.cEvict("%rax")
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
        this.cFlush()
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
        var rs = this.cRead(src, "")
        var i = this.cFind(dst)
        if i >= 0 && this.c_regs[i] == rs {
            this.c_dirty[i] = true
            return
        }
        this.cBind(dst, rs)
    }

    copyD(src: int, dst: int): void {
        this.cDrop(src)
        this.cDrop(dst)
        this.e("  movsd " + (string)src + "(%rbp), %xmm0")
        this.e("  movsd %xmm0, " + (string)dst + "(%rbp)")
    }

    immW(dst: int, v: int): void {
        var r = this.cAlloc("")
        this.e("  movq $" + (string)v + ", " + r)
        /* 常量写穿：立即落栈并留干净映射（常量缓存脏值没有收益，
         * 但读命中能省一次加载） */
        this.cBindStore(dst, r)
    }

    constD(dst: int, label: string): void {
        this.cDrop(dst)
        this.e("  movsd " + label + "(%rip), %xmm0")
        this.e("  movsd %xmm0, " + (string)dst + "(%rbp)")
    }

    /* 二元运算的目的寄存器：寄存器 ra 里的值即将被结果覆盖，
     * 因此在计算前必须先把 ra 上原来的槽（即 a）落栈并解绑，
     * 否则事后的"绑定 dst"会把运算结果写进 a 的栈槽。 */
    cArithDest(a: int, dst: int): string {
        var ra = this.cRead(a, "")
        var i = this.cFind(a)
        if i < 0 || a == dst {
            return ra
        }
        this.cStoreAt(i)
        this.cRemoveAt(i)
        return ra
    }

    arithW(op: string, a: int, b: int, dst: int): void {
        if op == "<<" || op == ">>" {
            /* 移位计数必须在 %cl */
            var ra0 = this.cRead(a, "%rcx")
            var ia0 = this.cFind(a)
            if ia0 >= 0 && a != dst {
                this.cStoreAt(ia0)
                this.cRemoveAt(ia0)
            }
            var rb0 = this.cRead(b, ra0)
            if rb0 != "%rcx" {
                this.cEvict("%rcx")
                this.e("  movq " + rb0 + ", %rcx")
            }
            if op == "<<" {
                this.e("  shlq %cl, " + ra0)
            } else {
                this.e("  sarq %cl, " + ra0)
            }
            this.cBind(dst, ra0)
            return
        }
        var ra = this.cArithDest(a, dst)
        var rb = this.cRead(b, ra)
        if op == "+" {
            this.e("  addq " + rb + ", " + ra)
        } else if op == "-" {
            this.e("  subq " + rb + ", " + ra)
        } else if op == "*" {
            this.e("  imulq " + rb + ", " + ra)
        } else if op == "&" {
            this.e("  andq " + rb + ", " + ra)
        } else if op == "|" {
            this.e("  orq " + rb + ", " + ra)
        } else if op == "^" {
            this.e("  xorq " + rb + ", " + ra)
        }
        this.cBind(dst, ra)
    }

    arithD(op: string, a: int, b: int, dst: int): void {
        this.cDrop(a)
        this.cDrop(b)
        this.cDrop(dst)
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
        this.cFlush()
        this.e("  movq " + (string)a + "(%rbp), %rax")
        this.e("  movq " + (string)b + "(%rbp), %rcx")
        this.e("  cqto")
        this.e("  idivq %rcx")
        if rem {
            this.e("  movq %rdx, %rax")
        }
        this.cBind(dst, "%rax")
    }

    negW(off: int): void {
        var r = this.cRead(off, "")
        this.e("  negq " + r)
        this.cBind(off, r)
    }

    notW(off: int): void {
        var r = this.cRead(off, "")
        this.e("  notq " + r)
        this.cBind(off, r)
    }

    negD(off: int): void {
        this.cDrop(off)
        this.e("  movsd " + (string)off + "(%rbp), %xmm0")
        this.e("  movsd .Lnegzero(%rip), %xmm1")
        this.e("  xorpd %xmm1, %xmm0")
        this.e("  movsd %xmm0, " + (string)off + "(%rbp)")
    }

    setCmpW(op: string, a: int, b: int, dst: int): void {
        var ra = this.cRead(a, "")
        var rb = this.cRead(b, ra)
        this.e("  cmpq " + rb + ", " + ra)
        /* setcc 只写 %al，先把它上面的值落栈；目的寄存器现取一个空闲的 */
        var rt = this.cAlloc("")
        this.cEvict("%rax")
        this.e("  " + this.setcc(op) + " %al")
        this.e("  movzbq %al, " + rt)
        this.cBind(dst, rt)
    }

    setCmpD(op: string, a: int, b: int, dst: int): void {
        this.cDrop(a)
        this.cDrop(b)
        this.cDrop(dst)
        this.e("  movsd " + (string)a + "(%rbp), %xmm0")
        this.e("  movsd " + (string)b + "(%rbp), %xmm1")
        this.e("  ucomisd %xmm1, %xmm0")
        /* setcc 只写 %al：先把 %rax 上的缓存值落栈 */
        this.cEvict("%rax")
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
        this.cFlush()
        this.e("  jmp " + l)
    }

    lbl(l: string): void {
        this.cFlush()
        this.e(l + ":")
    }

    brZero(off: int, l: string): void {
        var r = this.cRead(off, "")
        this.e("  testq " + r + ", " + r)
        this.cFlush()
        this.e("  je " + l)
    }

    brNonZero(off: int, l: string): void {
        var r = this.cRead(off, "")
        this.e("  testq " + r + ", " + r)
        this.cFlush()
        this.e("  jne " + l)
    }

    brCmpW(op: string, a: int, b: int, l: string): void {
        var ra = this.cRead(a, "")
        var rb = this.cRead(b, ra)
        this.e("  cmpq " + rb + ", " + ra)
        /* 先比较再落栈：movq 不影响标志位 */
        this.cFlush()
        this.e("  " + this.jcc(op) + " " + l)
    }

    brCmpD(op: string, a: int, b: int, l: string): void {
        this.cDrop(a)
        this.cDrop(b)
        this.e("  movsd " + (string)a + "(%rbp), %xmm0")
        this.e("  movsd " + (string)b + "(%rbp), %xmm1")
        this.e("  ucomisd %xmm1, %xmm0")
        this.cFlush()
        this.e("  " + this.jccF(op) + " " + l)
    }

    placeArgs(offs: Vector<int>, floats: Vector<bool>): void {
        this.cFlush()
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
    placeArgsC(offs: Vector<int>, floats: Vector<bool>): void {
        this.cFlush()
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
    syscall(offs: Vector<int>): void {
        this.cFlush()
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
        this.cFlush()
        this.e("  call " + sym)
        /* 调用后调用者保存寄存器内容未知，缓存全部作废 */
        this.cClearMaps()
    }

    callPtr(off: int): void {
        this.cFlush()
        this.e("  movq " + (string)off + "(%rbp), %rax")
        this.e("  call *%rax")
        this.cClearMaps()
    }

    /* 异常展开：%rax = handler 帧 [0]=prev [8]=保存的 rbp [16]=目标地址 */
    unwindJump(frame: int): void {
        this.cFlush()
        this.e("  movq " + (string)frame + "(%rbp), %rax")
        this.e("  movq 8(%rax), %rbp")
        this.e("  movq 16(%rax), %r11")
        this.e("  jmp *%r11")
    }

    vcallSlot(slot: int): void {
        this.cFlush()
        this.e("  movq (" + this.argReg(0) + "), %rax")
        this.e("  movq (%rax), %r11")
        this.e("  movq " + (string)(8 * slot) + "(%r11), %rax")
        this.e("  call *%rax")
        this.cClearMaps()
    }

    callSlotOfTab(tabOff: int, slot: int): void {
        this.cFlush()
        this.e("  movq " + (string)tabOff + "(%rbp), %r11")
        this.e("  movq " + (string)(8 * slot) + "(%r11), %rax")
        this.e("  call *%rax")
        this.cClearMaps()
    }

    takeRet(dst: int, isFloat: bool): void {
        if isFloat {
            this.cDrop(dst)
            this.e("  movsd %xmm0, " + (string)dst + "(%rbp)")
            return
        }
        /* 返回值在 %rax（调用点已清空缓存） */
        this.cBind(dst, "%rax")
    }

    retVal(off: int, isFloat: bool): void {
        if isFloat {
            this.cDrop(off)
            this.e("  movsd " + (string)off + "(%rbp), %xmm0")
            return
        }
        var r = this.cRead(off, "%rax")
        /* 先把全部脏值落栈（return 之后控制流可能继续在别处用到它们），
         * 再把返回值放进 %rax —— 落栈只是写内存，不会破坏 r 里的值。 */
        this.cFlush()
        if r != "%rax" {
            this.e("  movq " + r + ", %rax")
        }
    }

    sitof(intSlot: int, dblSlot: int): void {
        this.cDrop(intSlot)
        this.cDrop(dblSlot)
        this.cEvict("%rax")
        this.e("  movq " + (string)intSlot + "(%rbp), %rax")
        this.e("  cvtsi2sdq %rax, %xmm0")
        this.e("  movsd %xmm0, " + (string)dblSlot + "(%rbp)")
    }

    ftoi(dblSlot: int, intSlot: int): void {
        this.cDrop(dblSlot)
        this.cDrop(intSlot)
        this.cEvict("%rax")
        this.e("  movsd " + (string)dblSlot + "(%rbp), %xmm0")
        this.e("  cvttsd2si %xmm0, %rax")
        this.e("  movq %rax, " + (string)intSlot + "(%rbp)")
    }

    loadFld(baseSlot: int, off: int, dst: int): void {
        var rb = this.cRead(baseSlot, "")
        var rd = this.cAlloc(rb)
        this.e("  movq " + (string)off + "(" + rb + "), " + rd)
        this.cBind(dst, rd)
    }

    /* 容器元素寻址（一次成型，避免逐槽搬运）：
     *   len = coll[32]；无符号比较 idx >= len 一次判掉 idx<0 与 idx>=len；
     *   dst = coll[48] + idx*stride
     * 内置汇编器只接受寄存器操作数（且移位只支持 %cl 计数），所以先取到寄存器再乘。 */
    elemAddr(coll: int, idx: int, stride: int, dst: int, lbad: string): void {
        this.cFlush()
        this.e("  movq " + (string)coll + "(%rbp), %rax")
        this.e("  movq " + (string)idx + "(%rbp), %rcx")
        this.e("  movq 32(%rax), %rdx")
        this.e("  cmpq %rdx, %rcx")
        this.e("  jae " + lbad)
        this.e("  movq $" + (string)stride + ", %rdx")
        this.e("  imulq %rdx, %rcx")
        this.e("  movq 48(%rax), %rdx")
        this.e("  addq %rdx, %rcx")
        this.cBindStore(dst, "%rcx")
    }

    /* 原生数组元素寻址：元素宽度取对象头 ESz(56) */
    elemAddrN(coll: int, idx: int, dst: int, lbad: string): void {
        this.cFlush()
        this.e("  movq " + (string)coll + "(%rbp), %rax")
        this.e("  movq " + (string)idx + "(%rbp), %rcx")
        this.e("  movq 32(%rax), %rdx")
        this.e("  cmpq %rdx, %rcx")
        this.e("  jae " + lbad)
        this.e("  movq 56(%rax), %rdx")
        this.e("  imulq %rdx, %rcx")
        this.e("  movq 48(%rax), %rdx")
        this.e("  addq %rdx, %rcx")
        this.cBindStore(dst, "%rcx")
    }

    storeFld(baseSlot: int, off: int, src: int): void {
        var rb = this.cRead(baseSlot, "")
        var rs = this.cRead(src, rb)
        this.e("  movq " + rs + ", " + (string)off + "(" + rb + ")")
    }

    /* 按自然宽度读：1/2 字节用 movs?q / movz?q 扩展成 64 位，
     * 4 字节有符号用 movslq、无符号用 movl（32 位写寄存器自动零扩展）。 */
    loadFldN(baseSlot: int, off: int, dst: int, w: int, sgn: bool): void {
        var rb = this.cRead(baseSlot, "")
        var mem = (string)off + "(" + rb + ")"
        if w == 4 && !sgn {
            this.cEvict("%rax")
            this.e("  movl " + mem + ", %eax")
            this.cBind(dst, "%rax")
            return
        }
        var rd = this.cAlloc(rb)
        if w == 1 {
            if sgn {
                this.e("  movsbq " + mem + ", " + rd)
            } else {
                this.e("  movzbq " + mem + ", " + rd)
            }
        } else if w == 2 {
            if sgn {
                this.e("  movswq " + mem + ", " + rd)
            } else {
                this.e("  movzwq " + mem + ", " + rd)
            }
        } else {
            this.e("  movslq " + mem + ", " + rd)
        }
        this.cBind(dst, rd)
    }

    /* 按自然宽度写：只写低 1/2/4 字节（x86 编码要求源在 %dl/%dx/%edx） */
    storeFldN(baseSlot: int, off: int, src: int, w: int): void {
        var rb = this.cRead2(baseSlot, "%rdx", "")
        /* 源值必须避开基址寄存器：临时槽的"地址被取过"标记会让基址不走缓存，
         * 此时若源值又落进同一个寄存器，基址就被覆盖成源值（野写）。 */
        var rs = this.cRead2(src, rb, "")
        if rs != "%rdx" {
            this.cEvict("%rdx")
            this.e("  movq " + rs + ", %rdx")
        }
        if w == 1 {
            this.e("  movb %dl, " + (string)off + "(" + rb + ")")
        } else if w == 2 {
            this.e("  movw %dx, " + (string)off + "(" + rb + ")")
        } else {
            this.e("  movl %edx, " + (string)off + "(" + rb + ")")
        }
    }

    addrOf(dst: int, off: int): void {
        /* 取地址前必须把栈上一切都写实：取到的是内存地址，16 字节装箱值
         * 的另一半（off+8）也可能只活在寄存器里。之后把这些槽永久标记为
         * "可能被指针改写"，不再参与缓存。 */
        this.cFlush()
        this.cMarkAddr(off)
        this.cMarkAddr(off + 8)
        this.cMarkAddr(off - 8)
        this.cEvict("%rax")
        this.e("  leaq " + (string)off + "(%rbp), %rax")
        this.cBind(dst, "%rax")
    }

    addrSym(dst: int, sym: string): void {
        this.cEvict("%rax")
        this.e("  leaq " + sym + "(%rip), %rax")
        this.cBind(dst, "%rax")
    }

    ldSymD(dst: int, label: string): void {
        this.cDrop(dst)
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
