// ============================================================================
// YI 正式编译器 —— riscv64（RV64GC / LP64）自带汇编器（RV64 / RV64F 指令）
//
// 覆盖 RiscvBackend（backend_riscv.y）产出的全部指令形式：
//   整数 add/sub/mul/and/or/xor/sll/sra/slt/sltu/div/rem/addi/xori/lui/li
//   访存 ld/sd/lbu/sb/la、浮点 fld/fsd/fadd.d/fsub.d/fmul.d/fdiv.d/fsgnjn.d
//   浮点比较 feq.d/flt.d/fle.d、转换 fcvt.d.l/fcvt.l.d
//   分支 beq/bne/blt/bge/beqz/bnez/j/call/ret、jalr、ecall
//
// 重定位（内部统一编号）：4=REL32、1=ADDR64、
//   10=R_RISCV_HI20（auipc/la 高 20 位）、11=R_RISCV_LO12_I（低 12 位）、
//   12=R_RISCV_JAL（±1MB 范围 jal 偏移）。
// ============================================================================

import "strconv"
/* 整包导入：符号写「包名.名字」 */

class RvFixup {
    var sec: CoffSec
    var off: int = 0
    var name: string = ""
    var kind: int = 12

    init(sec: CoffSec, off: int, name: string, kind: int) {
        this.sec = sec
        this.off = off
        this.name = name
        this.kind = kind
    }
}

class RiscvAsm {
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
    var fixups: Vector<RvFixup>
    var errors: int = 0
    var lineNo: int = 0

    init(file: string, lines: Vector<string>, bag: DiagBag) {
        this.file = file
        this.lines = lines
        this.bag = bag
        this.w = new CoffWriter()
        this.w.setMachine(0x5032)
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
        this.bag.error(this.file, this.lineNo, 1, "A0003", msg)
    }

    /* ------------------------------------------------------------ 字节输出 */

    ins32(v: int): void {
        this.cur.data.writeUint32LE(v & 0xFFFFFFFF)
    }

    curOff(): int {
        return this.cur.data.length()
    }

    /* ------------------------------------------------------------ 寄存器 */

    regNum(name: string): int {
        var n = name
        if n == "zero" {
            return 0
        }
        if n == "ra" {
            return 1
        }
        if n == "sp" {
            return 2
        }
        if n == "gp" {
            return 3
        }
        if n == "tp" {
            return 4
        }
        if n.startsWith("t") && n.length == 2 {
            var ti = strconv.atoi(n.substring(1, 1))
            if ti < 3 {
                return 5 + ti
            }
            return 24 + ti     /* t3=28 t4=29 t5=30 t6=31 */
        }
        if n == "fp" || n == "s0" {
            return 8
        }
        if n == "s1" {
            return 9
        }
        if n.startsWith("s") && n.length <= 3 {
            return 16 + strconv.atoi(n.substring(1, n.length - 1))   /* s2=18 ... s11=27 */
        }
        if n.startsWith("a") {
            return 10 + strconv.atoi(n.substring(1, n.length - 1))
        }
        if n.startsWith("x") {
            return strconv.atoi(n.substring(1, n.length - 1))
        }
        return -1
    }

    /* 浮点寄存器 fa0-fa7 → 10-17，f0-f31、ft0-ft11、fs0-fs11 */
    fregNum(name: string): int {
        var n = name
        if n.startsWith("fa") {
            return 10 + strconv.atoi(n.substring(2, n.length - 2))
        }
        if n.startsWith("ft") {
            return 0 + strconv.atoi(n.substring(2, n.length - 2))
        }
        if n.startsWith("fs") {
            return 8 + strconv.atoi(n.substring(2, n.length - 2))
        }
        if n.startsWith("f") {
            return strconv.atoi(n.substring(1, n.length - 1))
        }
        return -1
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
                this.fixups.add(new RvFixup(this.cur, off, v, 1))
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

    /* "123" / "0(t0)" 里的位移 */
    memDisp(s: string): int {
        var p = 0
        while p < s.length {
            if s.charCodeAt(p) == '(' {
                break
            }
            p += 1
        }
        if p == 0 {
            return 0
        }
        return strconv.atoi(s.substring(0, p))
    }

    memBase(s: string): int {
        var p = 0
        while p < s.length {
            if s.charCodeAt(p) == '(' {
                break
            }
            p += 1
        }
        var q = p + 1
        while q < s.length {
            if s.charCodeAt(q) == ')' {
                break
            }
            q += 1
        }
        return this.regNum(this.trim(s.substring(p + 1, q - p - 1)))
    }

    /* ------------------------------------------------------------ 编码 */

    /* R 型 */
    rType(f7: int, rs2: int, rs1: int, f3: int, rd: int, op: int): void {
        this.ins32((f7 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op)
    }

    /* I 型 */
    iType(imm: int, rs1: int, f3: int, rd: int, op: int): void {
        this.ins32(((imm & 4095) << 20) | (rs1 << 15) | (f3 << 12) | (rd << 7) | op)
    }

    /* S 型 */
    sType(imm: int, rs2: int, rs1: int, f3: int, op: int): void {
        var lo = imm & 31
        var hi = (imm >> 5) & 127
        this.ins32((hi << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) | (lo << 7) | op)
    }

    /* B 型（分支） */
    bType(imm: int, rs2: int, rs1: int, f3: int): void {
        var b12 = (imm >> 12) & 1
        var b11 = (imm >> 11) & 1
        var b10_5 = (imm >> 5) & 63
        var b4_1 = (imm >> 1) & 15
        this.ins32((b12 << 31) | (b10_5 << 25) | (rs2 << 20) | (rs1 << 15) | (f3 << 12) |
                   (b4_1 << 8) | (b11 << 7) | 0x63)
    }

    /* J 型（jal） */
    jType(imm: int, rd: int): void {
        var b20 = (imm >> 20) & 1
        var b10_1 = (imm >> 1) & 1023
        var b11 = (imm >> 11) & 1
        var b19_12 = (imm >> 12) & 255
        this.ins32((b20 << 31) | (b10_1 << 21) | (b11 << 20) | (b19_12 << 12) | (rd << 7) | 0x6F)
    }

    /* li：addi / lui+addi / 64 位（高 32 位左移 32 后加低 32 位） */
    li(rd: int, v: int): void {
        if v >= -2048 && v <= 2047 {
            this.iType(v, 0, 0, rd, 0x13)
            return
        }
        var hi = v >> 32
        var lo = v - (hi * 4294967296)
        if hi == 0 && v > 0 {
            this.li32(rd, v)
            return
        }
        if hi == 0 - 1 && lo < 0 {
            this.li32(rd, v)
            return
        }
        /* 64 位：li hi; slli rd, rd, 32（RV64 shamt 占 bit[25:20]）; li t6, lo; add rd, rd, t6 */
        this.li32(rd, hi)
        this.ins32((32 << 20) | (rd << 15) | (1 << 12) | (rd << 7) | 0x13)
        this.li32(31, lo)
        this.rType(0, 31, rd, 0, rd, 0x33)      /* add rd, rd, t6 */
    }

    /* 32 位有符号立即数：lui + addi */
    li32(rd: int, v: int): void {
        if v >= -2048 && v <= 2047 {
            this.iType(v, 0, 0, rd, 0x13)
            return
        }
        var hi = (v + 2048) >> 12
        var lo = v - (hi << 12)
        this.ins32(((hi & 0xFFFFF) << 12) | (rd << 7) | 0x37)
        this.iType(lo, rd, 0, rd, 0x13)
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
            this.ins32(0x00008067)
            return
        }
        if mn == "ecall" {
            this.ins32(0x00000073)
            return
        }
        if mn == "nop" {
            this.ins32(0x00000013)
            return
        }
        if mn == "j" {
            this.jType(0, 0)
            this.fixups.add(new RvFixup(this.cur, this.curOff() - 4, ops[0], 12))
            return
        }
        if mn == "call" {
            /* call sym：jal ra, sym（AUIPC+JALR 由链接器优化；此处直接 jal） */
            this.jType(0, 1)
            this.fixups.add(new RvFixup(this.cur, this.curOff() - 4, ops[0], 12))
            return
        }
        if mn == "beqz" || mn == "bnez" {
            var f3 = 0
            if mn == "bnez" {
                f3 = 1
            }
            this.bType(0, 0, this.regNum(ops[0]), f3)
            this.fixups.add(new RvFixup(this.cur, this.curOff() - 4, ops[1], 12))
            return
        }
        if mn == "beq" || mn == "bne" || mn == "blt" || mn == "bge" {
            var f32 = 0
            if mn == "bne" {
                f32 = 1
            } else if mn == "blt" {
                f32 = 4
            } else if mn == "bge" {
                f32 = 5
            }
            this.bType(0, this.regNum(ops[1]), this.regNum(ops[0]), f32)
            this.fixups.add(new RvFixup(this.cur, this.curOff() - 4, ops[2], 12))
            return
        }
        if mn == "jalr" {
            /* jalr ra, 0(t0) 或 jalr t0 */
            var rdv = this.regNum(ops[0])
            if ops.length > 1 {
                this.iType(this.memDisp(ops[1]), this.memBase(ops[1]), 0, rdv, 0x67)
            } else {
                this.iType(0, rdv, 0, 1, 0x67)
            }
            return
        }
        if mn == "la" {
            /* auipc rd, hi20 + addi rd, rd, lo12（两条重定位） */
            var rd2 = this.regNum(ops[0])
            this.ins32((rd2 << 7) | 0x17)
            this.fixups.add(new RvFixup(this.cur, this.curOff() - 4, ops[1], 10))
            this.iType(0, rd2, 0, rd2, 0x13)
            this.fixups.add(new RvFixup(this.cur, this.curOff() - 4, ops[1], 11))
            return
        }
        if mn == "li" {
            this.li(this.regNum(ops[0]), this.opsImm(ops[1]))
            return
        }
        if mn == "addi" {
            this.iType(this.opsImm(ops[2]), this.regNum(ops[1]), 0, this.regNum(ops[0]), 0x13)
            return
        }
        if mn == "xori" {
            this.iType(this.opsImm(ops[2]), this.regNum(ops[1]), 4, this.regNum(ops[0]), 0x13)
            return
        }
        if mn == "add" || mn == "sub" || mn == "and" || mn == "or" || mn == "xor" ||
           mn == "sll" || mn == "srl" || mn == "sra" || mn == "slt" || mn == "sltu" ||
           mn == "mul" || mn == "div" || mn == "rem" {
            var f7 = 0
            var f33 = 0
            if mn == "add" {
                f7 = 0
                f33 = 0
            } else if mn == "sub" {
                f7 = 32
                f33 = 0
            } else if mn == "sll" {
                f7 = 0
                f33 = 1
            } else if mn == "slt" {
                f7 = 0
                f33 = 2
            } else if mn == "sltu" {
                f7 = 0
                f33 = 3
            } else if mn == "xor" {
                f7 = 0
                f33 = 4
            } else if mn == "sra" {
                f7 = 32
                f33 = 5
            } else if mn == "srl" {
                f7 = 0
                f33 = 5
            } else if mn == "or" {
                f7 = 0
                f33 = 6
            } else if mn == "and" {
                f7 = 0
                f33 = 7
            } else if mn == "mul" {
                f7 = 1
                f33 = 0
            } else if mn == "div" {
                f7 = 1
                f33 = 4
            } else {
                f7 = 1
                f33 = 6
            }
            this.rType(f7, this.regNum(ops[2]), this.regNum(ops[1]), f33, this.regNum(ops[0]), 0x33)
            return
        }
        if mn == "neg" {
            this.rType(32, this.regNum(ops[1]), 0, 0, this.regNum(ops[0]), 0x33)
            return
        }
        if mn == "not" {
            this.iType(-1, this.regNum(ops[1]), 4, this.regNum(ops[0]), 0x13)
            return
        }
        if mn == "seqz" {
            this.iType(1, this.regNum(ops[1]), 3, this.regNum(ops[0]), 0x13)
            return
        }
        if mn == "snez" {
            this.rType(0, this.regNum(ops[1]), 0, 3, this.regNum(ops[0]), 0x33)
            return
        }
        if mn == "ld" || mn == "lbu" {
            var lf3 = 3
            if mn == "lbu" {
                lf3 = 4
            }
            this.iType(this.memDisp(ops[1]), this.memBase(ops[1]), lf3, this.regNum(ops[0]), 0x03)
            return
        }
        if mn == "sd" || mn == "sb" {
            var sf3 = 3
            if mn == "sb" {
                sf3 = 0
            }
            this.sType(this.memDisp(ops[1]), this.regNum(ops[0]), this.memBase(ops[1]), sf3, 0x23)
            return
        }
        if mn == "fld" || mn == "fsd" {
            if mn == "fld" {
                this.iType(this.memDisp(ops[1]), this.memBase(ops[1]), 3, this.fregNum(ops[0]), 0x07)
            } else {
                this.sType(this.memDisp(ops[1]), this.fregNum(ops[0]), this.memBase(ops[1]), 3, 0x27)
            }
            return
        }
        if mn == "fadd.d" || mn == "fsub.d" || mn == "fmul.d" || mn == "fdiv.d" {
            var ff3 = 0
            if mn == "fsub.d" {
                ff3 = 1
            } else if mn == "fmul.d" {
                ff3 = 2
            } else if mn == "fdiv.d" {
                ff3 = 3
            }
            this.rType(1, this.fregNum(ops[2]), this.fregNum(ops[1]), ff3, this.fregNum(ops[0]), 0x53)
            return
        }
        if mn == "fsgnjn.d" {
            this.rType(17, this.fregNum(ops[2]), this.fregNum(ops[1]), 1, this.fregNum(ops[0]), 0x53)
            return
        }
        if mn == "feq.d" || mn == "flt.d" || mn == "fle.d" {
            var cf3 = 2
            if mn == "flt.d" {
                cf3 = 1
            } else if mn == "fle.d" {
                cf3 = 0
            }
            this.rType(81, this.fregNum(ops[2]), this.fregNum(ops[1]), cf3, this.regNum(ops[0]), 0x53)
            return
        }
        if mn == "fcvt.d.l" {
            /* FCVT.D.L fa0, t0：rs2=2 */
            this.rType(105, 2, this.regNum(ops[1]), 0, this.fregNum(ops[0]), 0x53)
            return
        }
        if mn == "fcvt.l.d" {
            /* FCVT.L.D t0, fa0：rs2=2（rs2[1]=64 位，rs2[0]=有符号/无符号） */
            this.rType(97, 2, this.fregNum(ops[1]), 0, this.regNum(ops[0]), 0x53)
            return
        }
        this.err("未实现的指令 '" + mn + "'")
    }

    opsImm(s: string): int {
        var t = s
        if t.startsWith("#") {
            t = t.substring(1, t.length - 1)
        }
        if !this.isNumber(t) {
            return 0
        }
        return strconv.atoi(t)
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
                if sname == f.sec.name && f.kind == 12 {
                    var delta = soff - f.off
                    var word = f.sec.data.getUint32(f.off) & 0xFFF
                    var imm20 = (delta >> 20) & 1
                    var imm10_1 = (delta >> 1) & 1023
                    var imm11 = (delta >> 11) & 1
                    var imm19_12 = (delta >> 12) & 255
                    f.sec.data.setUint32(f.off, (imm20 << 31) | (imm10_1 << 21) | (imm11 << 20) |
                                                (imm19_12 << 12) | word)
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
                if sname == f.sec.name && f.kind == 12 {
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
