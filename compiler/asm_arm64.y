// ============================================================================
// YI 正式编译器 —— arm64（AArch64）自带汇编器（汇编文本 → 机器码）
//
// 覆盖 Arm64Backend（backend_arm64.y）产出的全部指令形式（定长 4 字节）：
//   立即数 mov/movz/movk（含 64 位立即数展开）、adrp + add :lo12:
//   访存 ldr/str/ldrb/strb/ldp/stp（含前/后索引）
//   算术 add/sub/and/orr/eor/mul/msub/sdiv/lsl/asr/neg/mvn
//   比较 cset/cmp/fcmp、分支 b/b.cond/cbz/cbnz/bl/blr/ret
//   浮点 fadd/fsub/fmul/fdiv/fneg/scvtf/fcvtzs
//   系统调用 svc
//
// 重定位编号（内部统一）：4=REL32、1=ADDR64、2=ADDR32、8=ADRP 页高 21 位、
// 9=ADD 低 12 位、5=分支 imm26、6=条件分支 imm19。
// ============================================================================

import "strconv"
/* 整包导入：符号写「包名.名字」 */

class A64Fixup {
    var sec: CoffSec
    var off: int = 0
    var name: string = ""
    var kind: int = 5

    init(sec: CoffSec, off: int, name: string, kind: int) {
        this.sec = sec
        this.off = off
        this.name = name
        this.kind = kind
    }
}

class Arm64Asm {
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
    var fixups: Vector<A64Fixup>
    var errors: int = 0
    var lineNo: int = 0

    init(file: string, lines: Vector<string>, bag: DiagBag) {
        this.file = file
        this.lines = lines
        this.bag = bag
        this.w = new CoffWriter()
        this.w.setMachine(0xAA64)
        this.text = this.w.addSec(".text", 0x60000020)
        this.rdata = this.w.addSec(".rdata", 0x40000040)
        this.data = this.w.addSec(".data", 0xC0000040)
        this.cur = this.text
        this.labels = new Map<string, string>()
        this.globals = new Map<string, int>()
        this.fixups = []
        this.errors = 0
    }

    err(msg: string): void {
        this.errors += 1
        this.bag.error(this.file, this.lineNo, 1, "A0002", msg)
    }

    /* ------------------------------------------------------------ 字节输出 */

    ins32(v: int): void {
        this.cur.data.writeUint32LE(v & 0xFFFFFFFF)
    }

    curOff(): int {
        return this.cur.data.length()
    }

    /* ------------------------------------------------------------ 寄存器 */

    /* x0-x30 → 0-30，sp → 31，w0-w30 → 0-30（调用方区分宽度） */
    regNum(name: string): int {
        var n = name
        if n == "sp" || n == "xzr" || n == "wzr" {
            return 31
        }
        if n.length > 1 && (n.charCodeAt(0) == 'x' || n.charCodeAt(0) == 'w') {
            return strconv.atoi(n.substring(1, n.length - 1))
        }
        return -1
    }

    dregNum(name: string): int {
        var n = name
        if n.length > 1 && n.charCodeAt(0) == 'd' {
            return strconv.atoi(n.substring(1, n.length - 1))
        }
        return -1
    }

    /* 条件码编号（0=eq 1=ne 2=cs 3=cc 4=mi 5=pl 6=vs 7=vc 8=hi 9=ls 10=ge 11=lt 12=gt 13=le 14=al） */
    condCode(c: string): int {
        if c == "eq" {
            return 0
        }
        if c == "ne" {
            return 1
        }
        if c == "hs" || c == "cs" {
            return 2
        }
        if c == "lo" || c == "cc" {
            return 3
        }
        if c == "mi" {
            return 4
        }
        if c == "pl" {
            return 5
        }
        if c == "vs" {
            return 6
        }
        if c == "vc" {
            return 7
        }
        if c == "hi" {
            return 8
        }
        if c == "ls" {
            return 9
        }
        if c == "ge" {
            return 10
        }
        if c == "lt" {
            return 11
        }
        if c == "gt" {
            return 12
        }
        if c == "le" {
            return 13
        }
        return 14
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
            if ln.charCodeAt(ln.length - 1) == ':' {
                this.labels[ln.substring(0, ln.length - 1)] = this.cur.name + "|" + (string)this.curOff()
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
            this.globals[this.trim(ln.substring(6, ln.length - 6))] = 1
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
        if ln.startsWith(".quad") {
            var v = this.trim(ln.substring(5, ln.length - 5))
            var off = this.curOff()
            if this.isNumber(v) {
                var q = strconv.atoi(v)
                this.cur.data.writeUint32LE(q & 0xFFFFFFFF)
                this.cur.data.writeUint32LE((q >> 32) & 0xFFFFFFFF)
            } else {
                this.cur.data.writeUint32LE(0)
                this.cur.data.writeUint32LE(0)
                this.fixups.add(new A64Fixup(this.cur, off, v, 1))
            }
            return
        }
        if ln.startsWith(".double") {
            var t = this.trim(ln.substring(7, ln.length - 7))
            var bits = rt_mem_f64_bits(strconv.parse_float(t))
            this.cur.data.writeUint32LE(bits & 0xFFFFFFFF)
            this.cur.data.writeUint32LE((bits >> 32) & 0xFFFFFFFF)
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
            return
        }
        if ln.startsWith(".word") || ln.startsWith(".long") {
            var wv = strconv.atoi(this.trim(ln.substring(5, ln.length - 5)))
            this.cur.data.writeUint32LE(wv & 0xFFFFFFFF)
            return
        }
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
            if c == '[' {
                depth += 1
            } else if c == ']' {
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

    /* "#123" / "123" → 123；不是数字返回 -999999 */
    immOf(s: string): int {
        var t = s
        if t.startsWith("#") {
            t = t.substring(1, t.length - 1)
        }
        if !this.isNumber(t) {
            return -999999
        }
        return strconv.atoi(t)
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
        var ops = this.splitOps(this.trim(ln.substring(p, ln.length - p)))

        if mn == "ret" {
            this.ins32(0xD65F03C0)
            return
        }
        if mn == "svc" {
            this.ins32(0xD4000001 | ((this.immOf(ops[0]) & 0xFFFF) << 5))
            return
        }
        if mn == "nop" {
            this.ins32(0xD503201F)
            return
        }
        if mn == "brk" {
            this.ins32(0xD4200000 | ((this.immOf(ops[0]) & 0xFFFF) << 5))
            return
        }
        if mn == "b" {
            this.ins32(0x14000000)
            var bo = this.curOff() - 4
            this.fixups.add(new A64Fixup(this.cur, bo, ops[0], 5))
            return
        }
        if mn.startsWith("b.") {
            var cc = this.condCode(mn.substring(2, mn.length - 2))
            this.ins32(0x54000000 | cc)
            var bo2 = this.curOff() - 4
            this.fixups.add(new A64Fixup(this.cur, bo2, ops[0], 6))
            return
        }
        if mn == "bl" {
            this.ins32(0x94000000)
            var bo3 = this.curOff() - 4
            this.fixups.add(new A64Fixup(this.cur, bo3, ops[0], 5))
            return
        }
        if mn == "blr" {
            this.ins32(0xD63F0000 | (this.regNum(ops[0]) << 5))
            return
        }
        if mn == "cbz" || mn == "cbnz" {
            var r = this.regNum(ops[0])
            var base = 0xB4000000
            if mn == "cbnz" {
                base = 0xB5000000
            }
            if ops[0].startsWith("w") {
                base = 0x34000000
                if mn == "cbnz" {
                    base = 0x35000000
                }
            }
            this.ins32(base | r)
            this.fixups.add(new A64Fixup(this.cur, this.curOff() - 4, ops[1], 6))
            return
        }
        if mn == "mov" {
            this.mov(ops[0], ops[1])
            return
        }
        if mn == "movz" {
            this.ins32(0xD2800000 | ((this.immOf(ops[1]) & 0xFFFF) << 5) | this.regNum(ops[0]))
            return
        }
        if mn == "movk" {
            var hw = 0
            var k = 2
            while k < ops.length {
                var o = ops[k]
                if o.startsWith("lsl") {
                    var sh = this.immOf(o.substring(3, o.length - 3))
                    hw = sh / 16
                }
                k += 1
            }
            this.ins32(0xF2800000 | (hw << 21) | ((this.immOf(ops[1]) & 0xFFFF) << 5) | this.regNum(ops[0]))
            return
        }
        if mn == "adrp" {
            this.ins32(0x90000000 | this.regNum(ops[0]))
            this.fixups.add(new A64Fixup(this.cur, this.curOff() - 4, ops[1], 8))
            return
        }
        if mn == "add" {
            this.addSub(true, ops)
            return
        }
        if mn == "sub" {
            this.addSub(false, ops)
            return
        }
        if mn == "and" || mn == "orr" || mn == "eor" {
            var base2 = 0x8A000000
            if mn == "orr" {
                base2 = 0xAA000000
            } else if mn == "eor" {
                base2 = 0xCA000000
            }
            var rd = this.regNum(ops[0])
            var rn = this.regNum(ops[1])
            var rm = this.regNum(ops[2])
            this.ins32(base2 | (rm << 16) | (rn << 5) | rd)
            return
        }
        if mn == "mul" {
            var rd2 = this.regNum(ops[0])
            var rn2 = this.regNum(ops[1])
            var rm2 = this.regNum(ops[2])
            this.ins32(0x9B007C00 | (rm2 << 16) | (rn2 << 5) | rd2)
            return
        }
        if mn == "msub" {
            var rd3 = this.regNum(ops[0])
            var rn3 = this.regNum(ops[1])
            var rm3 = this.regNum(ops[2])
            var ra3 = this.regNum(ops[3])
            this.ins32(0x9B008000 | (rm3 << 16) | (ra3 << 10) | (rn3 << 5) | rd3)
            return
        }
        if mn == "sdiv" {
            var rd4 = this.regNum(ops[0])
            var rn4 = this.regNum(ops[1])
            var rm4 = this.regNum(ops[2])
            this.ins32(0x9AC00C00 | (rm4 << 16) | (rn4 << 5) | rd4)
            return
        }
        if mn == "lsl" || mn == "lsr" || mn == "asr" {
            var shbase = 0x9AC02000
            if mn == "lsr" {
                shbase = 0x9AC02400
            } else if mn == "asr" {
                shbase = 0x9AC02800
            }
            var rd5 = this.regNum(ops[0])
            var rn5 = this.regNum(ops[1])
            var rm5 = this.regNum(ops[2])
            this.ins32(shbase | (rm5 << 16) | (rn5 << 5) | rd5)
            return
        }
        if mn == "neg" {
            /* SUB Rd, XZR, Rm */
            this.ins32(0xCB0003E0 | (this.regNum(ops[1]) << 16) | this.regNum(ops[0]))
            return
        }
        if mn == "mvn" {
            /* ORN Rd, XZR, Rm */
            this.ins32(0xAA2003E0 | (this.regNum(ops[1]) << 16) | this.regNum(ops[0]))
            return
        }
        if mn == "cmp" {
            this.ins32(0xEB00001F | (this.regNum(ops[1]) << 16) | (this.regNum(ops[0]) << 5))
            return
        }
        if mn == "cset" {
            /* CSINC Rd, XZR, XZR, invert(cond) */
            var cond = this.condCode(ops[1])
            var inv = cond ^ 1
            this.ins32(0x9A9F07E0 | (inv << 12) | this.regNum(ops[0]))
            return
        }
        if mn == "fcmp" {
            this.ins32(0x1E612000 | (this.dregNum(ops[1]) << 16) | (this.dregNum(ops[0]) << 5))
            return
        }
        if mn == "fadd" || mn == "fsub" || mn == "fmul" || mn == "fdiv" {
            var fb = 0x1E602800
            if mn == "fsub" {
                fb = 0x1E603800
            } else if mn == "fmul" {
                fb = 0x1E600800
            } else if mn == "fdiv" {
                fb = 0x1E601800
            }
            var fd = this.dregNum(ops[0])
            var fn = this.dregNum(ops[1])
            var fm = this.dregNum(ops[2])
            this.ins32(fb | (fm << 16) | (fn << 5) | fd)
            return
        }
        if mn == "fneg" {
            this.ins32(0x1E614000 | (this.dregNum(ops[1]) << 16) | this.dregNum(ops[0]))
            return
        }
        if mn == "fcvt" {
            /* FCVT Dd, Dn（同精度时无操作） */
            this.ins32(0x1E604000 | (this.dregNum(ops[1]) << 16) | this.dregNum(ops[0]))
            return
        }
        if mn == "scvtf" {
            this.ins32(0x9E620000 | (this.regNum(ops[1]) << 5) | this.dregNum(ops[0]))
            return
        }
        if mn == "fcvtzs" {
            this.ins32(0x9E780000 | (this.dregNum(ops[1]) << 5) | this.regNum(ops[0]))
            return
        }
        if mn == "ldr" || mn == "str" || mn == "ldrb" || mn == "strb" {
            this.loadStore(mn, ops)
            return
        }
        if mn == "ldp" || mn == "stp" {
            this.loadStorePair(mn, ops)
            return
        }
        this.err("未实现的指令 '" + mn + "'")
    }

    /* mov：立即数 / 寄存器 / sp */
    mov(a: string, b: string): void {
        var rd = this.regNum(a)
        var iv = this.immOf(b)
        if iv != -999999 {
            /* MOVZ / MOVN / MOVZ+MOVK 展开 */
            if iv >= 0 && iv <= 0xFFFF {
                this.ins32(0xD2800000 | (iv << 5) | rd)
                return
            }
            if iv < 0 && (0 - iv - 1) <= 0xFFFF {
                this.ins32(0x92800000 | ((0 - iv - 1) << 5) | rd)
                return
            }
            var lo = iv & 0xFFFF
            var hi = (iv >> 16) & 0xFFFF
            this.ins32(0xD2800000 | (lo << 5) | rd)
            this.ins32(0xF2A00000 | (hi << 5) | rd)
            var hi2 = (iv >> 32) & 0xFFFF
            this.ins32(0xF2C00000 | (hi2 << 5) | rd)
            var hi3 = (iv >> 48) & 0xFFFF
            this.ins32(0xF2E00000 | (hi3 << 5) | rd)
            return
        }
        var rs = this.regNum(b)
        if rs == 31 {
            /* mov xD, sp → add xD, sp, #0 */
            this.ins32(0x910003E0 | rd)
            return
        }
        if rd == 31 {
            /* mov sp, xN → add sp, xN, #0 */
            this.ins32(0x9100001F | (rs << 5))
            return
        }
        /* mov xD, xN → orr xD, xzr, xN */
        this.ins32(0xAA0003E0 | (rs << 5) | rd)
    }

    /* add/sub：寄存器或立即数 */
    addSub(isAdd: bool, ops: Vector<string>): void {
        var rd = this.regNum(ops[0])
        var rn = this.regNum(ops[1])
        var o2 = ops[2]
        if o2.startsWith(":lo12:") {
            /* add xD, xN, :lo12:sym（页内低 12 位由链接器回填） */
            var b0 = 0x91000000
            if !isAdd {
                b0 = 0xD1000000
            }
            this.ins32(b0 | (rn << 5) | rd)
            this.fixups.add(new A64Fixup(this.cur, this.curOff() - 4,
                                         o2.substring(6, o2.length - 6), 9))
            return
        }
        var iv = this.immOf(o2)
        if iv != -999999 {
            var b1 = 0x91000000
            if !isAdd {
                b1 = 0xD1000000
            }
            if iv >= 0 && iv <= 4095 {
                this.ins32(b1 | ((iv & 4095) << 10) | (rn << 5) | rd)
                return
            }
            if iv < 0 && (0 - iv) <= 4095 {
                var b3 = 0xD1000000
                if !isAdd {
                    b3 = 0x91000000
                }
                this.ins32(b3 | ((0 - iv) << 10) | (rn << 5) | rd)
                return
            }
            /* 超出 12 位立即数：movz x16, #imm 后寄存器运算 */
            this.ins32(0xD2800000 | (((iv & 0xFFFF)) << 5) | 16)
            this.ins32(0xF2A00000 | ((((iv >> 16) & 0xFFFF)) << 5) | 16)
            var b2r = 0x8B000000
            if !isAdd {
                b2r = 0xCB000000
            }
            this.ins32(b2r | (16 << 16) | (rn << 5) | rd)
            return
        }
        var rm = this.regNum(o2)
        var b2 = 0x8B000000
        if !isAdd {
            b2 = 0xCB000000
        }
        this.ins32(b2 | (rm << 16) | (rn << 5) | rd)
    }

    /* 取出 "[xN]" / "[xN, #imm]" / "[sp, #-16]!" / "[sp], #16" 的基址与位移 */
    baseOf(op: string): int {
        var p = 0
        while p < op.length {
            if op.charCodeAt(p) == '[' {
                break
            }
            p += 1
        }
        var q = p + 1
        while q < op.length {
            var c = op.charCodeAt(q)
            if c == ']' || c == ',' {
                break
            }
            q += 1
        }
        return this.regNum(this.trim(op.substring(p + 1, q - p - 1)))
    }

    /* 方括号内的位移（无位移返回 0） */
    bracketDisp(op: string): int {
        var p = 0
        while p < op.length {
            if op.charCodeAt(p) == ',' {
                break
            }
            p += 1
        }
        if p >= op.length {
            return 0
        }
        var q = p + 1
        while q < op.length {
            var c = op.charCodeAt(q)
            if c == ']' {
                break
            }
            q += 1
        }
        return this.immOf(this.trim(op.substring(p + 1, q - p - 1)))
    }

    /* 方括号之后的位移（后索引形式 "[sp], #16"） */
    postDisp(op: string): int {
        var p = 0
        while p < op.length {
            if op.charCodeAt(p) == ']' {
                break
            }
            p += 1
        }
        if p + 1 >= op.length {
            return 0
        }
        return this.immOf(this.trim(op.substring(p + 1, op.length - p - 1)))
    }

    loadStore(mn: string, ops: Vector<string>): void {
        var op = ops[1]
        var rt = this.regNum(ops[0])
        var isD = this.dregNum(ops[0]) >= 0
        if isD {
            rt = this.dregNum(ops[0])
        }
        var base = this.baseOf(op)
        var disp = this.bracketDisp(op)
        var scale = 8
        if mn == "ldrb" || mn == "strb" {
            scale = 1
        }
        var scaled = disp / scale
        if mn == "ldr" {
            if isD {
                this.ins32(0xFD400000 | ((scaled & 4095) << 10) | (base << 5) | rt)
            } else {
                this.ins32(0xF9400000 | ((scaled & 4095) << 10) | (base << 5) | rt)
            }
            return
        }
        if mn == "str" {
            if isD {
                this.ins32(0xFD000000 | ((scaled & 4095) << 10) | (base << 5) | rt)
            } else {
                this.ins32(0xF9000000 | ((scaled & 4095) << 10) | (base << 5) | rt)
            }
            return
        }
        if mn == "ldrb" {
            this.ins32(0x39400000 | ((scaled & 4095) << 10) | (base << 5) | rt)
            return
        }
        this.ins32(0x39000000 | ((scaled & 4095) << 10) | (base << 5) | rt)
    }

    loadStorePair(mn: string, ops: Vector<string>): void {
        var t1 = this.regNum(ops[0])
        var t2 = this.regNum(ops[1])
        var op = ops[2]
        var base = this.baseOf(op)
        var pre = op.indexOf("!") >= 0
        var disp = 0
        if pre {
            disp = this.bracketDisp(op)
        } else {
            disp = this.postDisp(op)
        }
        var imm7 = (disp / 8) & 127
        var b0 = 0xA9000000     /* stp 偏移 */
        if mn == "ldp" {
            b0 = 0xA9400000
            if pre {
                b0 = 0xA9C00000
            } else if disp != 0 {
                b0 = 0xA8C00000
            }
        } else if pre {
            b0 = 0xA9800000
        } else if disp != 0 {
            b0 = 0xA8800000
        }
        this.ins32(b0 | (imm7 << 15) | (t2 << 10) | (base << 5) | t1)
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
                var same = sname == f.sec.name
                if same && (f.kind == 5 || f.kind == 6) {
                    /* 同节分支：直接回填相对偏移 */
                    var delta = soff - f.off
                    var word = f.sec.data.getUint32(f.off)
                    if f.kind == 5 {
                        word = word | ((delta / 4) & 0x3FFFFFF)
                    } else {
                        word = word | (((delta / 4) & 0x7FFFF) << 5)
                    }
                    f.sec.data.setUint32(f.off, word)
                } else if same && (f.kind == 8 || f.kind == 9) {
                    /* 同节 adrp/add：仍生成重定位（页面归属由链接器决定） */
                    f.sec.relocs.add(new CoffRel(f.off, f.name, f.kind))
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
                if sname == f.sec.name && (f.kind == 5 || f.kind == 6) {
                    continue
                }
                this.w.addSym(f.name, this.w.secIndex(sname), soff, false)
            } else if !this.w.symDefined(f.name) {
                this.w.addSym(f.name, 0, 0, true)
            }
        }
    }

    objBytes(): Buffer {
        return this.w.write()
    }
}
