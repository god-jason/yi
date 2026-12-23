// ============================================================================
// YI 正式编译器 —— x86-32 自带汇编器（汇编文本 → 机器码 → COFF 目标文件）
//
// 覆盖 X86Backend（backend_x86.y）产出的全部指令形式：
//   数据传送 movl/movb/movzbl/leal/pushl/popl
//   算术逻辑 addl/subl/imull/andl/orl/xorl/shll/sarl/negl/notl/idivl/cltd
//   比较跳转 cmpl/testl/setcc/jcc/jmp/call/ret
//   SSE 标量 movsd/addsd/subsd/mulsd/divsd/ucomisd/xorpd/cvtsi2sd/cvttsd2si
//   系统调用 int $0x80
//
// 两遍式：第一遍收集标签与待定符号，第二遍（resolve）回填同节相对引用或
// 生成重定位项（内部统一编号：4=REL32、2=ADDR32、1=ADDR64）。
// 机器类型写入 COFF 头 0x14C（i386）。
// ============================================================================

import "strconv"
/* 整包导入：符号写「包名.名字」 */

class X86Fixup {
    var sec: CoffSec
    var off: int = 0
    var name: string = ""
    var kind: int = 4     /* 4 = REL32，2 = ADDR32，1 = ADDR64 */

    init(sec: CoffSec, off: int, name: string, kind: int) {
        this.sec = sec
        this.off = off
        this.name = name
        this.kind = kind
    }
}

class X86Asm {
    var file: string = ""
    var lines: Vector<string>
    var bag: DiagBag
    var w: CoffWriter
    var text: CoffSec
    var rdata: CoffSec
    var data: CoffSec
    var cur: CoffSec
    var labels: Map<string, string>
    var globals: Map<string, int>
    var fixups: Vector<X86Fixup>
    var errors: int = 0
    var lineNo: int = 0
    var code: Buffer

    init(file: string, lines: Vector<string>, bag: DiagBag) {
        this.file = file
        this.lines = lines
        this.bag = bag
        this.w = new CoffWriter()
        this.w.setMachine(0x14C)
        this.text = this.w.addSec(".text", 0x60000020)
        this.rdata = this.w.addSec(".rdata", 0x40000040)
        this.data = this.w.addSec(".data", 0xC0000040)
        this.cur = this.text
        this.labels = new Map<string, string>()
        this.globals = new Map<string, int>()
        this.fixups = []
        this.code = new Buffer()
        this.errors = 0
    }

    err(msg: string): void {
        this.errors += 1
        this.bag.error(this.file, this.lineNo, 1, "A0001", msg)
    }

    /* ------------------------------------------------------------ 字节输出 */

    b8(v: int): void {
        this.code.writeUint8(v & 255)
    }

    b32(v: int): void {
        this.code.writeUint8(v & 255)
        this.code.writeUint8((v >> 8) & 255)
        this.code.writeUint8((v >> 16) & 255)
        this.code.writeUint8((v >> 24) & 255)
    }

    flush(): int {
        var off = this.cur.data.length()
        this.cur.data.appendBytes(this.code, 0, this.code.length())
        this.code.clear()
        return off
    }

    curOff(): int {
        return this.cur.data.length() + this.code.length()
    }

    rel32(name: string): void {
        var off = this.curOff()
        this.b32(0)
        this.fixups.add(new X86Fixup(this.cur, off, name, 4))
    }

    /* 32 位绝对地址（`movl $sym, %eax` 与 .long sym） */
    abs32(name: string): void {
        var off = this.curOff()
        this.b32(0)
        this.fixups.add(new X86Fixup(this.cur, off, name, 2))
    }

    /* ------------------------------------------------------------ 寄存器 */

    regNum(name: string): int {
        var n = name
        if n.length > 0 && n.charCodeAt(0) == '%' {
            n = n.substring(1, n.length - 1)
        }
        if n == "eax" {
            return 0
        }
        if n == "ecx" {
            return 1
        }
        if n == "edx" {
            return 2
        }
        if n == "ebx" {
            return 3
        }
        if n == "esp" {
            return 4
        }
        if n == "ebp" {
            return 5
        }
        if n == "esi" {
            return 6
        }
        if n == "edi" {
            return 7
        }
        if n == "al" {
            return 0
        }
        if n == "cl" {
            return 1
        }
        if n == "dl" {
            return 2
        }
        if n == "bl" {
            return 3
        }
        /* 16 位写法（访存宽度 2 用） */
        if n == "ax" {
            return 0
        }
        if n == "cx" {
            return 1
        }
        if n == "dx" {
            return 2
        }
        if n == "bx" {
            return 3
        }
        if n == "sp" {
            return 4
        }
        if n == "bp" {
            return 5
        }
        if n == "si" {
            return 6
        }
        if n == "di" {
            return 7
        }
        return -1
    }

    xmmNum(name: string): int {
        var n = name
        if n.length > 0 && n.charCodeAt(0) == '%' {
            n = n.substring(1, n.length - 1)
        }
        if n.startsWith("xmm") {
            return strconv.atoi(n.substring(3, n.length - 3))
        }
        return -1
    }

    modrm(mod: int, reg: int, rm: int): void {
        this.b8((mod << 6) | ((reg & 7) << 3) | (rm & 7))
    }

    fits8(v: int): bool {
        return v >= -128 && v <= 127
    }

    /* 内存操作数 reg 域 = reg，基址 base，位移 disp */
    memOperand(reg: int, base: int, disp: int): void {
        if base == 4 {
            /* esp 必须走 SIB */
            if disp == 0 {
                this.modrm(0, reg, 4)
                this.b8(0x24)
            } else if this.fits8(disp) {
                this.modrm(1, reg, 4)
                this.b8(0x24)
                this.b8(disp)
            } else {
                this.modrm(2, reg, 4)
                this.b8(0x24)
                this.b32(disp)
            }
            return
        }
        if disp == 0 && base != 5 {
            this.modrm(0, reg, base)
            return
        }
        if this.fits8(disp) {
            this.modrm(1, reg, base)
            this.b8(disp)
            return
        }
        this.modrm(2, reg, base)
        this.b32(disp)
    }

    /* 内存操作数 base + index（比例 1） */
    memOperandIdx(reg: int, base: int, index: int, disp: int): void {
        if disp == 0 && base != 5 {
            this.modrm(0, reg, 4)
            this.b8(((index & 7) << 3) | (base & 7))
            return
        }
        if this.fits8(disp) {
            this.modrm(1, reg, 4)
            this.b8(((index & 7) << 3) | (base & 7))
            this.b8(disp)
            return
        }
        this.modrm(2, reg, 4)
        this.b8(((index & 7) << 3) | (base & 7))
        this.b32(disp)
    }

    /* ------------------------------------------------------------ 操作数 */

    isReg(s: string): bool {
        return s.length > 0 && s.charCodeAt(0) == '%'
    }

    isImm(s: string): bool {
        return s.length > 0 && s.charCodeAt(0) == '$'
    }

    immText(s: string): string {
        return s.substring(1, s.length - 1)
    }

    immValue(s: string): int {
        return strconv.atoi(this.immText(s))
    }

    parenAt(s: string): int {
        var i = 0
        while i < s.length {
            if s.charCodeAt(i) == '(' {
                return i
            }
            i += 1
        }
        return -1
    }

    isMem(s: string): bool {
        return this.parenAt(s) >= 0
    }

    memDisp(s: string): int {
        var p = this.parenAt(s)
        if p <= 0 {
            return 0
        }
        return strconv.atoi(s.substring(0, p))
    }

    memBase(s: string): string {
        var p = this.parenAt(s)
        var q = p + 1
        while q < s.length {
            var c = s.charCodeAt(q)
            if c == ')' || c == ',' {
                break
            }
            q += 1
        }
        return s.substring(p + 1, q - p - 1)
    }

    hasIndex(s: string): bool {
        var p = this.parenAt(s)
        var i = p + 1
        while i < s.length {
            var c = s.charCodeAt(i)
            if c == ')' {
                return false
            }
            if c == ',' {
                return true
            }
            i += 1
        }
        return false
    }

    memIndexReg(s: string): string {
        var p = this.parenAt(s)
        var start = -1
        var i = p + 1
        while i < s.length {
            var c = s.charCodeAt(i)
            if c == ',' {
                start = i + 1
            }
            if c == ')' {
                break
            }
            i += 1
        }
        if start < 0 {
            return ""
        }
        return this.trim(s.substring(start, i - start))
    }

    /* 操作数是"标签"（绝对内存或绝对立即符号） */
    isSym(s: string): bool {
        if s.length == 0 {
            return false
        }
        var c = s.charCodeAt(0)
        if c == '$' || c == '%' {
            return false
        }
        return !this.isNumber(s)
    }

    isNumber(s: string): bool {
        if s.length == 0 {
            return false
        }
        var c = s.charCodeAt(0)
        if c == '-' || c == '+' {
            return s.length > 1
        }
        return c >= '0' && c <= '9'
    }

    /* ------------------------------------------------------------ 行处理 */

    trim(s: string): string {
        var a = 0
        var n = s.length
        while a < n {
            var c = s.charCodeAt(a)
            if c != ' ' && c != '\t' {
                break
            }
            a += 1
        }
        while n > a {
            var c2 = s.charCodeAt(n - 1)
            if c2 != ' ' && c2 != '\t' && c2 != '\r' {
                break
            }
            n -= 1
        }
        return s.substring(a, n - a)
    }

    assemble(): bool {
        var i = 0
        while i < this.lines.length {
            this.lineNo = i + 1
            var ln = this.trim(this.lines[i])
            if ln.length == 0 {
                i += 1
                continue
            }
            if ln.charCodeAt(0) == '#' {
                /* # 注释 / #loc 行号标记：x86 路径忽略调试信息 */
            } else if ln.charCodeAt(ln.length - 1) == ':' {
                this.defineLabel(ln.substring(0, ln.length - 1))
            } else if ln.charCodeAt(0) == '.' {
                this.directive(ln)
            } else {
                this.instruction(ln)
            }
            i += 1
        }
        this.resolve()
        this.buildSymbols()
        return this.errors == 0
    }

    defineLabel(name: string): void {
        this.labels[name] = this.cur.name + "|" + (string)this.curOff()
    }

    padTo(align: int): void {
        while this.cur.data.length() % align != 0 {
            this.cur.data.writeUint8(0)
        }
    }

    directive(ln: string): void {
        if ln == ".text" {
            this.cur = this.text
            return
        }
        if ln.startsWith(".section") {
            var name = this.trim(ln.substring(8, ln.length - 8))
            if name == ".rdata" || name == ".rodata" || name == "__TEXT,__const" {
                this.cur = this.rdata
            } else if name == ".data" || name == "__DATA,__data" {
                this.cur = this.data
            } else if name == ".text" {
                this.cur = this.text
            } else {
                this.cur = this.rdata
            }
            return
        }
        if ln.startsWith(".globl") || ln.startsWith(".global") {
            var g = this.trim(ln.substring(6, ln.length - 6))
            this.globals[g] = 1
            return
        }
        if ln.startsWith(".p2align") || ln.startsWith(".align") {
            var p = 0
            while p < ln.length {
                if ln.charCodeAt(p) == ' ' {
                    break
                }
                p += 1
            }
            var n = strconv.atoi(this.trim(ln.substring(p, ln.length - p)))
            var align = 1
            while n > 0 {
                align = align * 2
                n -= 1
            }
            this.padTo(align)
            return
        }
        if ln.startsWith(".long") {
            var v = this.trim(ln.substring(5, ln.length - 5))
            if this.isNumber(v) {
                this.b32(strconv.atoi(v))
                this.flush()
            } else {
                var off = this.curOff()
                this.b32(0)
                this.flush()
                this.fixups.add(new X86Fixup(this.cur, off, v, 2))
            }
            return
        }
        if ln.startsWith(".quad") {
            /* 32 位目标不产生 8 字节符号引用，仅写常量 */
            var q = strconv.atoi(this.trim(ln.substring(5, ln.length - 5)))
            this.b32(q & 0xFFFFFFFF)
            this.b32((q >> 32) & 0xFFFFFFFF)
            this.flush()
            return
        }
        if ln.startsWith(".double") {
            var t = this.trim(ln.substring(7, ln.length - 7))
            var bits = rt_mem_f64_bits(strconv.parse_float(t))
            this.b32(bits & 0xFFFFFFFF)
            this.b32((bits >> 32) & 0xFFFFFFFF)
            this.flush()
            return
        }
        if ln.startsWith(".asciz") || ln.startsWith(".string") {
            var p2 = 0
            while p2 < ln.length {
                if ln.charCodeAt(p2) == ' ' {
                    break
                }
                p2 += 1
            }
            this.emitString(this.trim(ln.substring(p2, ln.length - p2)))
            this.flush()
            return
        }
        if ln.startsWith(".byte") {
            var t2 = this.trim(ln.substring(5, ln.length - 5))
            this.b8(strconv.atoi(t2) & 255)
            this.flush()
            return
        }
    }

    emitString(raw: string): void {
        var s = raw
        if s.length >= 2 && s.charCodeAt(0) == '"' && s.charCodeAt(s.length - 1) == '"' {
            s = s.substring(1, s.length - 2)
        }
        var i = 0
        while i < s.length {
            var c = s.charCodeAt(i)
            if c == '\\' && i + 1 < s.length {
                var e = s.charCodeAt(i + 1)
                if e == 'n' {
                    this.cur.data.writeUint8(10)
                } else if e == 't' {
                    this.cur.data.writeUint8(9)
                } else if e == 'r' {
                    this.cur.data.writeUint8(13)
                } else if e == '"' {
                    this.cur.data.writeUint8(34)
                } else if e == '\\' {
                    this.cur.data.writeUint8(92)
                } else if e == '0' {
                    this.cur.data.writeUint8(0)
                } else {
                    this.cur.data.writeUint8(e)
                }
                i += 2
            } else {
                this.cur.data.writeUint8(c & 255)
                i += 1
            }
        }
        this.cur.data.writeUint8(0)
    }

    splitOps(rest: string): Vector<string> {
        var out: Vector<string> = []
        var depth = 0
        var start = 0
        var i = 0
        while i < rest.length {
            var c = rest.charCodeAt(i)
            if c == '(' {
                depth += 1
            } else if c == ')' {
                depth -= 1
            } else if c == ',' && depth == 0 {
                out.add(this.trim(rest.substring(start, i - start)))
                start = i + 1
            }
            i += 1
        }
        var tail = this.trim(rest.substring(start, rest.length - start))
        if tail.length > 0 {
            out.add(tail)
        }
        return out
    }

    /* 通用整数指令：dst=rm，src=reg（0x01 / 0x29 / 0x21 ...） */
    encRR(op: int, srcReg: int, dstReg: int): void {
        this.b8(op)
        this.modrm(3, srcReg, dstReg)
    }

    /* reg ← mem 形式（0x8B / 0x3B / ...），返回内存操作数 reg 域 */
    encMemToReg(op: int, reg: int, mem: string, ext: int): void {
        var base = this.regNum(this.memBase(mem))
        var disp = this.memDisp(mem)
        this.b8(op)
        if this.hasIndex(mem) {
            var idx = this.regNum(this.memIndexReg(mem))
            this.memOperandIdx(reg, base, idx, disp)
        } else if base < 0 {
            /* 绝对地址：mod=0 rm=5 disp32（带符号时生成重定位） */
            this.modrm(0, reg, 5)
            this.abs32(mem)
        } else {
            this.memOperand(reg, base, disp)
        }
    }

    /* ------------------------------------------------------------ 指令 */

    instruction(ln: string): void {
        var p = 0
        while p < ln.length {
            if ln.charCodeAt(p) == ' ' || ln.charCodeAt(p) == '\t' {
                break
            }
            p += 1
        }
        var mn = ln.substring(0, p)
        var rest = this.trim(ln.substring(p, ln.length - p))
        var ops = this.splitOps(rest)

        if mn == "pushl" {
            if this.isReg(ops[0]) {
                this.b8(0x50 + this.regNum(ops[0]))
            } else if this.isImm(ops[0]) {
                this.b8(0x68)
                this.b32(this.immValue(ops[0]))
            }
            this.flush()
            return
        }
        if mn == "popl" {
            this.b8(0x58 + this.regNum(ops[0]))
            this.flush()
            return
        }
        if mn == "ret" {
            this.b8(0xC3)
            this.flush()
            return
        }
        if mn == "cltd" {
            this.b8(0x99)
            this.flush()
            return
        }
        if mn == "int" {
            this.b8(0xCD)
            this.b8(this.immValue(ops[0]) & 255)
            this.flush()
            return
        }
        if mn == "movl" {
            this.movl(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "movb" {
            this.movb(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "movzbl" || mn == "movsbl" || mn == "movzwl" || mn == "movswl" {
            var opx = 0xB6
            if mn == "movsbl" {
                opx = 0xBE
            } else if mn == "movzwl" {
                opx = 0xB7
            } else if mn == "movswl" {
                opx = 0xBF
            }
            this.movzx(opx, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "movw" {
            this.movw(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "leal" {
            var d = this.regNum(ops[1])
            var b = this.regNum(this.memBase(ops[0]))
            var dp = this.memDisp(ops[0])
            this.b8(0x8D)
            this.memOperand(d, b, dp)
            this.flush()
            return
        }
        if mn == "addl" || mn == "subl" || mn == "andl" || mn == "orl" || mn == "xorl" {
            var ext = 0
            var op = 0x01
            if mn == "subl" {
                ext = 5
                op = 0x29
            } else if mn == "andl" {
                ext = 4
                op = 0x21
            } else if mn == "orl" {
                ext = 1
                op = 0x09
            } else if mn == "xorl" {
                ext = 6
                op = 0x31
            }
            if this.isImm(ops[0]) {
                var iv = this.immValue(ops[0])
                if this.isReg(ops[1]) {
                    var r1 = this.regNum(ops[1])
                    if this.fits8(iv) {
                        this.b8(0x83)
                        this.modrm(3, ext, r1)
                        this.b8(iv)
                    } else {
                        this.b8(0x81)
                        this.modrm(3, ext, r1)
                        this.b32(iv)
                    }
                }
            } else if this.isReg(ops[0]) {
                this.encRR(op, this.regNum(ops[0]), this.regNum(ops[1]))
            } else {
                /* mem, reg */
                var src = this.regNum(ops[1])
                var base0 = this.regNum(this.memBase(ops[0]))
                this.b8(op)
                this.memOperand(src, base0, this.memDisp(ops[0]))
            }
            this.flush()
            return
        }
        if mn == "imull" {
            var s2 = this.regNum(ops[0])
            var d2 = this.regNum(ops[1])
            this.b8(0x0F)
            this.b8(0xAF)
            this.modrm(3, d2, s2)
            this.flush()
            return
        }
        if mn == "shll" || mn == "sarl" {
            var ext2 = 4
            if mn == "sarl" {
                ext2 = 7
            }
            this.b8(0xD3)
            this.modrm(3, ext2, this.regNum(ops[1]))
            this.flush()
            return
        }
        if mn == "negl" || mn == "notl" {
            var ext3 = 3
            if mn == "notl" {
                ext3 = 2
            }
            this.b8(0xF7)
            this.modrm(3, ext3, this.regNum(ops[0]))
            this.flush()
            return
        }
        if mn == "idivl" || mn == "divl" {
            var ext4 = 7
            if mn == "divl" {
                ext4 = 6
            }
            this.b8(0xF7)
            this.modrm(3, ext4, this.regNum(ops[0]))
            this.flush()
            return
        }
        if mn == "cmpl" {
            if this.isReg(ops[1]) {
                var dst = this.regNum(ops[1])
                if this.isReg(ops[0]) {
                    this.encRR(0x39, this.regNum(ops[0]), dst)
                } else if this.isImm(ops[0]) {
                    this.b8(0x81)
                    this.modrm(3, 7, dst)
                    this.b32(this.immValue(ops[0]))
                } else {
                    this.encMemToReg(0x3B, dst, ops[0], 0)
                }
            }
            this.flush()
            return
        }
        if mn == "testl" {
            if this.isReg(ops[0]) && this.isReg(ops[1]) {
                this.encRR(0x85, this.regNum(ops[0]), this.regNum(ops[1]))
            } else if this.isImm(ops[0]) && this.isReg(ops[1]) {
                this.b8(0xF7)
                this.modrm(3, 0, this.regNum(ops[1]))
                this.b32(this.immValue(ops[0]))
            }
            this.flush()
            return
        }
        if mn.startsWith("set") {
            this.b8(0x0F)
            this.b8(0x90 + this.ccCode(mn.substring(3, mn.length - 3)))
            this.modrm(3, 0, this.regNum(ops[0]))
            this.flush()
            return
        }
        if mn == "jmp" {
            if ops[0].length > 0 && ops[0].charCodeAt(0) == '*' {
                /* jmp *%eax：间接跳转 */
                var jr = this.regNum(ops[0].substring(1, ops[0].length - 1))
                this.b8(0xFF)
                this.modrm(3, 4, jr)
                this.flush()
                return
            }
            this.b8(0xE9)
            this.rel32(ops[0])
            this.flush()
            return
        }
        if mn.startsWith("j") {
            var cc = this.ccCode(mn.substring(1, mn.length - 1))
            this.b8(0x0F)
            this.b8(0x80 + cc)
            this.rel32(ops[0])
            this.flush()
            return
        }
        if mn == "call" {
            var o0 = ops[0]
            if o0.length > 0 && o0.charCodeAt(0) == '*' {
                /* call *%eax */
                this.b8(0xFF)
                this.modrm(3, 2, this.regNum(o0.substring(1, o0.length - 1)))
            } else {
                this.b8(0xE8)
                this.rel32(o0)
            }
            this.flush()
            return
        }
        if mn == "movsd" {
            this.movsd(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "addsd" || mn == "subsd" || mn == "mulsd" || mn == "divsd" {
            var op2 = 0x58
            if mn == "subsd" {
                op2 = 0x5C
            } else if mn == "mulsd" {
                op2 = 0x59
            } else if mn == "divsd" {
                op2 = 0x5E
            }
            this.sse(op2, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "ucomisd" {
            this.b8(0x66)
            this.b8(0x0F)
            this.b8(0x2E)
            this.modrm(3, this.xmmNum(ops[1]), this.xmmNum(ops[0]))
            this.flush()
            return
        }
        if mn == "xorpd" {
            this.b8(0x66)
            this.b8(0x0F)
            this.b8(0x57)
            this.modrm(3, this.xmmNum(ops[1]), this.xmmNum(ops[0]))
            this.flush()
            return
        }
        if mn == "cvtsi2sd" {
            this.b8(0xF2)
            this.b8(0x0F)
            this.b8(0x2A)
            this.modrm(3, this.xmmNum(ops[1]), this.regNum(ops[0]))
            this.flush()
            return
        }
        if mn == "cvttsd2si" {
            this.b8(0xF2)
            this.b8(0x0F)
            this.b8(0x2C)
            this.modrm(3, this.regNum(ops[1]), this.xmmNum(ops[0]))
            this.flush()
            return
        }
        this.err("未实现的指令 '" + mn + "'")
        this.code.clear()
    }

    /* 条件码编号（与 x86 jcc/setcc 编码一致） */
    ccCode(op: string): int {
        if op == "e" || op == "z" || op == "==" {
            return 4
        }
        if op == "ne" || op == "nz" || op == "!=" {
            return 5
        }
        if op == "l" || op == "<" {
            return 12
        }
        if op == "le" || op == "<=" {
            return 14
        }
        if op == "g" || op == ">" {
            return 15
        }
        if op == "ge" || op == ">=" {
            return 13
        }
        if op == "b" {
            return 2
        }
        if op == "ae" {
            return 3
        }
        if op == "be" {
            return 6
        }
        if op == "a" {
            return 7
        }
        return 4
    }

    /* movl 的四种形式 */
    movl(a: string, b: string): void {
        if this.isImm(a) {
            var t = this.immText(a)
            if this.isReg(b) {
                var rd = this.regNum(b)
                this.b8(0xB8 + rd)
                if this.isNumber(t) {
                    this.b32(strconv.atoi(t))
                } else {
                    this.abs32(t)
                }
            } else if this.isMem(b) {
                var base = this.regNum(this.memBase(b))
                this.b8(0xC7)
                this.memOperand(0, base, this.memDisp(b))
                this.b32(this.immValue(a))
            }
            return
        }
        if this.isReg(a) {
            /* movl %r, %r 或 movl %r, mem */
            var rs = this.regNum(a)
            if this.isReg(b) {
                this.b8(0x89)
                this.modrm(3, rs, this.regNum(b))
            } else if this.isMem(b) {
                var base2 = this.regNum(this.memBase(b))
                var disp2 = this.memDisp(b)
                this.b8(0x89)
                if this.hasIndex(b) {
                    this.memOperandIdx(rs, base2, this.regNum(this.memIndexReg(b)), disp2)
                } else if base2 < 0 {
                    this.modrm(0, rs, 5)
                    this.abs32(b)
                } else {
                    this.memOperand(rs, base2, disp2)
                }
            }
            return
        }
        if this.isMem(a) && this.isReg(b) {
            this.encMemToReg(0x8B, this.regNum(b), a, 0)
            return
        }
    }

    movb(a: string, b: string): void {
        var rs = this.regNum(a)
        var base = this.regNum(this.memBase(b))
        this.b8(0x88)
        if this.hasIndex(b) {
            this.memOperandIdx(rs, base, this.regNum(this.memIndexReg(b)), this.memDisp(b))
        } else {
            this.memOperand(rs, base, this.memDisp(b))
        }
    }

    movzbl(a: string, b: string): void {
        this.movzx(0xB6, a, b)
    }

    /* 扩展传送：op=0xB6/0xBE（1 字节）、0xB7/0xBF（2 字节） */
    movzx(op: int, a: string, b: string): void {
        var rd = this.regNum(b)
        this.b8(0x0F)
        this.b8(op)
        if this.isReg(a) {
            this.modrm(3, rd, this.regNum(a))
        } else if this.isMem(a) {
            var base = this.regNum(this.memBase(a))
            if this.hasIndex(a) {
                this.memOperandIdx(rd, base, this.regNum(this.memIndexReg(a)), this.memDisp(a))
            } else {
                this.memOperand(rd, base, this.memDisp(a))
            }
        }
    }

    /* 16 位写：0x66 前缀 + 0x89 /r */
    movw(a: string, b: string): void {
        var rs = this.regNum(a)
        var base = this.regNum(this.memBase(b))
        this.b8(0x66)
        this.b8(0x89)
        if this.hasIndex(b) {
            this.memOperandIdx(rs, base, this.regNum(this.memIndexReg(b)), this.memDisp(b))
        } else {
            this.memOperand(rs, base, this.memDisp(b))
        }
    }

    /* SSE 双精度：mem/reg → xmm 或 xmm → mem */
    movsd(a: string, b: string): void {
        if this.isReg(a) {
            var xs = this.xmmNum(a)
            if this.isReg(b) {
                this.b8(0xF2)
                this.b8(0x0F)
                this.b8(0x11)
                this.modrm(3, xs, this.xmmNum(b))
            } else if this.isMem(b) {
                var base = this.regNum(this.memBase(b))
                this.b8(0xF2)
                this.b8(0x0F)
                this.b8(0x11)
                this.memOperand(xs, base, this.memDisp(b))
            }
            return
        }
        var xd = this.xmmNum(b)
        if this.isReg(a) {
            this.b8(0xF2)
            this.b8(0x0F)
            this.b8(0x10)
            this.modrm(3, xd, this.xmmNum(a))
            return
        }
        this.b8(0xF2)
        this.b8(0x0F)
        this.b8(0x10)
        if this.isMem(a) {
            var base2 = this.regNum(this.memBase(a))
            this.memOperand(xd, base2, this.memDisp(a))
        } else {
            /* 绝对地址（.Lflt0 / .Lnegzero） */
            this.modrm(0, xd, 5)
            this.abs32(a)
        }
    }

    sse(op: int, a: string, b: string): void {
        var xs = this.xmmNum(a)
        var xd = this.xmmNum(b)
        this.b8(0xF2)
        this.b8(0x0F)
        this.b8(op)
        this.modrm(3, xd, xs)
    }

    /* ------------------------------------------------------------ 收尾 */

    labelSec(name: string): string {
        var v = this.labels[name]
        var i = 0
        while i < v.length {
            if v.charCodeAt(i) == '|' {
                return v.substring(0, i)
            }
            i += 1
        }
        return ""
    }

    labelOff(name: string): int {
        var v = this.labels[name]
        var i = 0
        while i < v.length {
            if v.charCodeAt(i) == '|' {
                return strconv.atoi(v.substring(i + 1, v.length - i - 1))
            }
            i += 1
        }
        return 0
    }

    resolve(): void {
        for f in this.fixups {
            if this.labels.has(f.name) {
                var sname = this.labelSec(f.name)
                var soff = this.labelOff(f.name)
                if sname == f.sec.name && f.kind == 4 {
                    var delta = soff - (f.off + 4)
                    f.sec.data.setUint32(f.off, delta)
                } else {
                    f.sec.relocs.add(new CoffRel(f.off, f.name, f.kind))
                }
            } else {
                f.sec.relocs.add(new CoffRel(f.off, f.name, f.kind))
            }
        }
    }

    buildSymbols(): void {
        for f in this.fixups {
            if this.globals.has(f.name) {
                if this.labels.has(f.name) {
                    this.w.addSym(f.name, this.w.secIndex(this.labelSec(f.name)),
                                 this.labelOff(f.name), true)
                }
            }
        }
        for g in this.globals {
            if this.labels.has(g) {
                this.w.addSym(g, this.w.secIndex(this.labelSec(g)), this.labelOff(g), true)
            } else if !this.w.symDefined(g) {
                this.w.addSym(g, 0, 0, true)
            }
        }
        for f in this.fixups {
            if this.labels.has(f.name) {
                var sname = this.labelSec(f.name)
                var soff = this.labelOff(f.name)
                if sname == f.sec.name && f.kind == 4 {
                    continue
                }
                this.w.addSym(f.name, this.w.secIndex(sname), soff, false)
            } else {
                if !this.w.symDefined(f.name) {
                    this.w.addSym(f.name, 0, 0, true)
                }
            }
        }
    }

    objBytes(): Buffer {
        return this.w.write()
    }
}
