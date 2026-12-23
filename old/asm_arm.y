// ============================================================================
// YI 正式编译器 —— armv7（A32 + VFPv3）自带汇编器（汇编文本 → 机器码）
//
// 覆盖 ArmBackend（backend_arm.y）产出的全部指令形式：
//   数据传送 mov/movw/movt/ldr/str/ldrb/strb/push/pop
//   算术逻辑 add/sub/rsb/and/orr/eor/mul/sdiv/mvn/lsl/asr
//   比较分支 cmp/b/b.cond/bl/blx/svc
//   VFP vadd/vsub/vmul/vdiv/vneg.f64、vcmp.f64、vmrs、vmov、vcvt、vldr/vstr
//
// 伪指令：`ldr Rd, =sym` 展开为 movw + movt（两条重定位，避免文字池）。
// 重定位（内部统一编号）：13=MOVW_ABS_NC（低 16 位）、14=MOVT_ABS（高 16 位）、
// 15=ARM 分支 imm24。
// ============================================================================

import "strconv"
/* 整包导入：符号写「包名.名字」 */

class ArmFixup {
    var sec: CoffSec
    var off: int = 0
    var name: string = ""
    var kind: int = 15

    init(sec: CoffSec, off: int, name: string, kind: int) {
        this.sec = sec
        this.off = off
        this.name = name
        this.kind = kind
    }
}

class ArmAsm {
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
    var fixups: Vector<ArmFixup>
    var errors: int = 0
    var lineNo: int = 0

    init(file: string, lines: Vector<string>, bag: DiagBag) {
        this.file = file
        this.lines = lines
        this.bag = bag
        this.w = new CoffWriter()
        this.w.setMachine(0x1C4)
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
        this.bag.error(this.file, this.lineNo, 1, "A0004", msg)
    }

    ins32(v: int): void {
        this.cur.data.writeUint32LE(v & 0xFFFFFFFF)
    }

    curOff(): int {
        return this.cur.data.length()
    }

    /* ------------------------------------------------------------ 寄存器 */

    regNum(name: string): int {
        var n = name
        if n == "sp" || n == "r13" {
            return 13
        }
        if n == "lr" || n == "r14" {
            return 14
        }
        if n == "pc" || n == "r15" {
            return 15
        }
        if n == "fp" || n == "r11" {
            return 11
        }
        if n == "ip" || n == "r12" {
            return 12
        }
        if n == "sl" || n == "r10" {
            return 10
        }
        if n == "sb" || n == "r9" {
            return 9
        }
        if n.startsWith("r") {
            return strconv.atoi(n.substring(1, n.length - 1))
        }
        return -1
    }

    dregNum(name: string): int {
        var n = name
        if n.startsWith("d") {
            return strconv.atoi(n.substring(1, n.length - 1))
        }
        return -1
    }

    sregNum(name: string): int {
        var n = name
        if n.startsWith("s") {
            return strconv.atoi(n.substring(1, n.length - 1))
        }
        return -1
    }

    /* 条件码（AL=14） */
    condCode(c: string): int {
        if c == "eq" {
            return 0
        }
        if c == "ne" {
            return 1
        }
        if c == "cs" || c == "hs" {
            return 2
        }
        if c == "cc" || c == "lo" {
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
        if ln.startsWith(".long") {
            var v = this.trim(ln.substring(5, ln.length - 5))
            var off = this.curOff()
            if this.isNumber(v) {
                this.cur.data.writeUint32LE(strconv.atoi(v) & 0xFFFFFFFF)
            } else {
                this.cur.data.writeUint32LE(0)
                this.fixups.add(new ArmFixup(this.cur, off, v, 2))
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
            if c == '(' || c == '{' {
                depth += 1
            } else if c == ')' || c == '}' {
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

    /* 立即数编码：8 位值 + 偶数位移（值为 -1 表示无法编码） */
    encImm(v: int): int {
        var x = v
        if x < 0 {
            x = x & 0xFFFFFFFF
        }
        var rot = 0
        while rot < 16 {
            var cand = this.ror32(x, rot * 2)
            if cand >= 0 && cand <= 255 {
                return (rot << 8) | cand
            }
            rot += 1
        }
        return -1
    }

    ror32(v: int, n: int): int {
        var x = v & 0xFFFFFFFF
        if n == 0 {
            return x
        }
        var lo = x >> n
        var hi = (x << (32 - n)) & 0xFFFFFFFF
        return (lo | hi) & 0xFFFFFFFF
    }

    /* 通用数据传送/运算（寄存器） */
    dpReg(cond: int, opcode: int, s: bool, rn: int, rd: int, rm: int): void {
        var w = (cond << 28) | (opcode << 21) | (rn << 16) | (rd << 12) | rm
        if s {
            w = w | (1 << 20)
        }
        this.ins32(w)
    }

    /* 数据运算（立即数） */
    dpImm(cond: int, opcode: int, s: bool, rn: int, rd: int, imm: int): void {
        var enc = this.encImm(imm)
        if enc < 0 {
            this.err("立即数无法编码：" + (string)imm)
            enc = 0
        }
        var w = (cond << 28) | (1 << 25) | (opcode << 21) | (rn << 16) | (rd << 12) | enc
        if s {
            w = w | (1 << 20)
        }
        this.ins32(w)
    }

    /* 访存：ldr/str/ldrb/strb（Rn + imm，U 位表示正负） */
    loadStore(cond: int, op: int, rd: int, rn: int, imm: int): void {
        var u = 1
        var a = imm
        if imm < 0 {
            u = 0
            a = 0 - imm
        }
        this.ins32((cond << 28) | (1 << 26) | (1 << 24) | (u << 23) | op | (rn << 16) |
                   (rd << 12) | (a & 4095))
    }

    /* 内存操作数：[rn] / [rn, #imm] → 基址；dispOf 取位移 */
    memBase(op: string): int {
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

    memDisp(op: string): int {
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
        var t = this.trim(op.substring(p + 1, q - p - 1))
        if t.startsWith("#") {
            t = t.substring(1, t.length - 1)
        }
        if !this.isNumber(t) {
            return 0
        }
        return strconv.atoi(t)
    }

    /* 寄存器列表 {r4, r5, lr} → 位掩码 */
    regMask(list: string): int {
        var s = this.trim(list)
        if s.startsWith("{") {
            s = s.substring(1, s.length - 1)
        }
        if s.length > 0 && s.charCodeAt(s.length - 1) == '}' {
            s = s.substring(0, s.length - 1)
        }
        var mask = 0
        var parts = this.splitOps(s)
        for p in parts {
            var r = this.regNum(this.trim(p))
            if r >= 0 {
                mask = mask | (1 << r)
            }
        }
        return mask
    }

    immOf(s: string): int {
        var t = this.trim(s)
        if t.startsWith("#") {
            t = t.substring(1, t.length - 1)
        }
        t = this.trim(t)
        if !this.isNumber(t) {
            return 0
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
        var cond = 14

        /* 带条件后缀的形式（movgt / beq / bls ...） */
        if mn.length >= 3 && mn != "movw" && mn != "movt" && mn != "svc" {
            var tail = mn.substring(mn.length - 2, 2)
            if tail == "eq" || tail == "ne" || tail == "cs" || tail == "hs" ||
               tail == "cc" || tail == "lo" || tail == "mi" || tail == "pl" ||
               tail == "vs" || tail == "vc" || tail == "hi" || tail == "ls" ||
               tail == "ge" || tail == "lt" || tail == "gt" || tail == "le" {
                var head = mn.substring(0, mn.length - 2)
                if head == "b" || head == "mov" || head == "add" || head == "sub" ||
                   head == "cmp" || head == "and" || head == "orr" || head == "eor" {
                    cond = this.condCode(tail)
                    mn = head
                }
            }
        }

        if mn == "b" {
            this.ins32((cond << 28) | 0x0A000000)
            this.fixups.add(new ArmFixup(this.cur, this.curOff() - 4, ops[0], 15))
            return
        }
        if mn == "bl" {
            this.ins32(0xEB000000)
            this.fixups.add(new ArmFixup(this.cur, this.curOff() - 4, ops[0], 15))
            return
        }
        if mn == "blx" {
            this.ins32(0xE12FFF30 | this.regNum(ops[0]))
            return
        }
        if mn == "bx" {
            this.ins32(0xE12FFF10 | this.regNum(ops[0]))
            return
        }
        if mn == "svc" {
            this.ins32(0xEF000000 | (this.immOf(ops[0]) & 0xFFFFFF))
            return
        }
        if mn == "movw" {
            var r16 = this.regNum(ops[0])
            var v16 = this.immOf(ops[1])
            this.ins32(0xE3000000 | ((v16 & 0xF000) << 4) | (r16 << 12) | (v16 & 4095))
            return
        }
        if mn == "movt" {
            var r17 = this.regNum(ops[0])
            var v17 = this.immOf(ops[1])
            this.ins32(0xE3400000 | ((v17 & 0xF000) << 4) | (r17 << 12) | (v17 & 4095))
            return
        }
        if mn == "mov" {
            this.movOp(cond, ops)
            return
        }
        if mn == "mvn" {
            this.dpReg(cond, 15, false, 0, this.regNum(ops[0]), this.regNum(ops[1]))
            return
        }
        if mn == "add" || mn == "sub" || mn == "rsb" || mn == "and" || mn == "orr" || mn == "eor" {
            var opc = 4
            if mn == "sub" {
                opc = 2
            } else if mn == "rsb" {
                opc = 3
            } else if mn == "and" {
                opc = 0
            } else if mn == "orr" {
                opc = 12
            } else if mn == "eor" {
                opc = 1
            }
            var rd = this.regNum(ops[0])
            var rn = this.regNum(ops[1])
            var o2 = this.trim(ops[2])
            if o2.startsWith("#") {
                this.dpImm(cond, opc, false, rn, rd, this.immOf(o2))
            } else {
                this.dpReg(cond, opc, false, rn, rd, this.regNum(o2))
            }
            return
        }
        if mn == "mul" {
            var rd2 = this.regNum(ops[0])
            var rn2 = this.regNum(ops[1])
            var rm2 = this.regNum(ops[2])
            this.ins32((cond << 28) | (rd2 << 16) | (rm2 << 8) | 0x90 | rn2)
            return
        }
        if mn == "sdiv" {
            var rd3 = this.regNum(ops[0])
            var rn3 = this.regNum(ops[1])
            var rm3 = this.regNum(ops[2])
            this.ins32(0xE710F010 | (rd3 << 16) | (rm3 << 8) | rn3)
            return
        }
        if mn == "lsl" || mn == "lsr" || mn == "asr" || mn == "ror" {
            var sh = 0x10
            if mn == "lsr" {
                sh = 0x30
            } else if mn == "asr" {
                sh = 0x50
            } else if mn == "ror" {
                sh = 0x70
            }
            var rd4 = this.regNum(ops[0])
            var rn4 = this.regNum(ops[1])
            var rm4 = this.regNum(ops[2])
            this.ins32((cond << 28) | 0x01A00000 | (rd4 << 12) | (rm4 << 8) | sh | rn4)
            return
        }
        if mn == "cmp" {
            var rn5 = this.regNum(ops[0])
            var o25 = this.trim(ops[1])
            if o25.startsWith("#") {
                this.dpImm(cond, 10, true, rn5, 0, this.immOf(o25))
            } else {
                this.dpReg(cond, 10, true, rn5, 0, this.regNum(o25))
            }
            return
        }
        if mn == "push" {
            this.ins32(0xE92D0000 | this.regMask(ops[0]))
            return
        }
        if mn == "pop" {
            this.ins32(0xE8BD0000 | this.regMask(ops[0]))
            return
        }
        if mn == "ldr" || mn == "str" || mn == "ldrb" || mn == "strb" {
            this.loadStoreOp(mn, ops)
            return
        }
        if mn == "vldr" || mn == "vstr" {
            var d0 = this.dregNum(ops[0])
            var base = this.memBase(ops[1])
            var disp = this.memDisp(ops[1])
            var u = 1
            if disp < 0 {
                u = 0
                disp = 0 - disp
            }
            var b0 = 0xED100B00
            if mn == "vstr" {
                b0 = 0xED000B00
            }
            this.ins32(b0 | (u << 23) | (base << 16) | (d0 << 12) | ((disp / 4) & 255))
            return
        }
        if mn == "vadd.f64" || mn == "vsub.f64" || mn == "vmul.f64" || mn == "vdiv.f64" {
            var op3 = 0xEE300B00
            if mn == "vsub.f64" {
                op3 = 0xEE300B40
            } else if mn == "vmul.f64" {
                op3 = 0xEE200B00
            } else if mn == "vdiv.f64" {
                op3 = 0xEE800B00
            }
            var dd = this.dregNum(ops[0])
            var dn = this.dregNum(ops[1])
            var dm = this.dregNum(ops[2])
            this.ins32(op3 | (dn << 16) | (dd << 12) | dm)
            return
        }
        if mn == "vneg.f64" {
            var vnd = this.dregNum(ops[1])
            this.ins32(0xEEB10B40 | (this.dregNum(ops[0]) << 12) | (vnd & 15) | ((vnd >> 4) << 5))
            return
        }
        if mn == "vcmp.f64" {
            var vcm = this.dregNum(ops[1])
            this.ins32(0xEEB40B40 | (this.dregNum(ops[0]) << 12) | (vcm & 15) | ((vcm >> 4) << 5))
            return
        }
        if mn == "vmrs" {
            /* vmrs APSR_nzcv, fpscr */
            this.ins32(0xEEF1FA10)
            return
        }
        if mn == "vmov" {
            this.vmovOp(ops)
            return
        }
        if mn == "vcvt.f64.s32" {
            /* VCVT.F64.S32 Dd, Sm */
            var dd2 = this.dregNum(ops[0])
            var sm = this.sregNum(ops[1])
            this.ins32(0xEEB80BC0 | ((dd2 & 15) << 12) | ((dd2 >> 4) << 22) |
                       ((sm >> 1) << 16) | ((sm & 1) << 5))
            return
        }
        if mn == "vcvt.s32.f64" {
            /* VCVT.S32.F64 Sd, Dm */
            var sd = this.sregNum(ops[0])
            var dm2 = this.dregNum(ops[1])
            this.ins32(0xEEBD0BC0 | ((sd >> 1) << 16) | ((sd & 1) << 7) |
                       ((dm2 & 15) << 12) | ((dm2 >> 4) << 22))
            return
        }
        this.err("未实现的指令 '" + mn + "'")
    }

    /* mov：立即数 / 寄存器 / sp */
    movOp(cond: int, ops: Vector<string>): void {
        var rd = this.regNum(ops[0])
        var o1 = this.trim(ops[1])
        if o1.startsWith("#") {
            this.dpImm(cond, 13, false, 0, rd, this.immOf(o1))
            return
        }
        var rm = this.regNum(o1)
        this.ins32((cond << 28) | 0x01A00000 | (rd << 12) | rm)
    }

    loadStoreOp(mn: string, ops: Vector<string>): void {
        var rd = this.regNum(ops[0])
        var op = this.trim(ops[1])
        if op.startsWith("=") {
            /* ldr Rd, =sym → movw + movt */
            var sym = this.trim(op.substring(1, op.length - 1))
            this.ins32(0xE3000000 | (rd << 12))
            this.fixups.add(new ArmFixup(this.cur, this.curOff() - 4, sym, 13))
            this.ins32(0xE3400000 | (rd << 12))
            this.fixups.add(new ArmFixup(this.cur, this.curOff() - 4, sym, 14))
            return
        }
        var base = this.memBase(op)
        var disp = this.memDisp(op)
        var opc = 0x05100000
        if mn == "str" {
            opc = 0x05000000
        } else if mn == "ldrb" {
            opc = 0x05500000
        } else if mn == "strb" {
            opc = 0x05400000
        }
        var u = 1
        var a = disp
        if disp < 0 {
            u = 0
            a = 0 - disp
        }
        this.ins32(0xE0000000 | (u << 23) | opc | (base << 16) | (rd << 12) | (a & 4095))
    }

    /* vmov：d0,r4,r5（两个核心寄存器）/ s0,r4 / r4,s0 */
    vmovOp(ops: Vector<string>): void {
        if ops.length == 3 {
            var d = this.dregNum(ops[0])
            var rt = this.regNum(ops[1])
            var rt2 = this.regNum(ops[2])
            this.ins32(0xEC400B10 | (rt2 << 16) | (rt << 12) | (d & 15) | ((d >> 4) << 5))
            return
        }
        var a = this.trim(ops[0])
        var b = this.trim(ops[1])
        if a.startsWith("s") {
            /* vmov Sd, Rt */
            var sd = this.sregNum(a)
            var rt3 = this.regNum(b)
            this.ins32(0xEE000A10 | (rt3 << 12) | ((sd & 1) << 7) | ((sd >> 1) << 16))
            return
        }
        /* vmov Rt, Sd */
        var rt4 = this.regNum(a)
        var sd2 = this.sregNum(b)
        this.ins32(0xEE100A10 | (rt4 << 12) | ((sd2 & 1) << 7) | ((sd2 >> 1) << 16))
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
                if sname == f.sec.name && f.kind == 15 {
                    /* 同节分支：目标地址 = 当前指令地址 + 8 + imm24*4 */
                    var delta = soff - (f.off + 8)
                    var word = f.sec.data.getUint32(f.off) & 0xFF000000
                    f.sec.data.setUint32(f.off, word | ((delta / 4) & 0xFFFFFF))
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
                if sname == f.sec.name && f.kind == 15 {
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
