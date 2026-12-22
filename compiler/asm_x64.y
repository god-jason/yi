// ============================================================================
// YI 正式编译器 —— 自研 x86-64 汇编器（GAS 文本 → COFF 目标文件）
//
// 设计说明：
//   指令后端（backend.y 的 X64Backend）产出的汇编文本是"受限 GAS 子集"：
//   寄存器只用到 rax/rcx/rdx/r8/r9/r11/rbp/rsp/al/cl 与 xmm0-4，内存操作数
//   只有 off(%rbp) / off(%rsp) / (%reg) / off(%reg) / sym(%rip) 五种形态。
//   本文件直接把这些行编码成机器码，按节累积到 Buffer，再由 coff.y 写成
//   COFF 目标文件 —— 因此 y i 不再需要外部汇编器（gcc -c）。
//
//   两遍式处理：
//     第一遍：逐行编码，遇到符号引用在指令里留 0 并登记"待定项"（Fixup），
//             标签定义时记录 (节, 偏移)。
//     第二遍：解析待定项 —— 同节相对跳转就地回填；跨节或外部符号生成
//             重定位项（REL32 / ADDR64），交给链接器处理。
// ============================================================================

import "strconv"
/* 整包导入：符号写「包名.名字」 */

/* 待定符号引用：在 fix.sec 的 fix.off 处需要写入目标的地址 */
class Fixup {
    var sec: CoffSec
    var off: int = 0
    var name: string = ""
    var kind: int = 4     /* 4 = REL32，1 = ADDR64 */

    init(sec: CoffSec, off: int, name: string, kind: int) {
        this.sec = sec
        this.off = off
        this.name = name
        this.kind = kind
    }
}

class X64Asm {
    var file: string = ""
    var lines: Vector<string>
    var bag: DiagBag
    var w: CoffWriter
    var text: CoffSec
    var rdata: CoffSec
    var data: CoffSec
    var cur: CoffSec
    var labels: Map<string, string>     /* 名字 → "节名|偏移" */
    var globals: Map<string, int>       /* .globl 声明过的名字 */
    var fixups: Vector<Fixup>
    var errors: int = 0
    var lineNo: int = 0
    var code: Buffer                    /* 当前指令的字节缓冲 */
    /* 调试信息收集：文件表 / 符号表（相对 .text 偏移）/ 行号表 */
    var dbgFiles: Vector<string>
    var dbgSyms: Vector<string>          /* "名字|偏移" */
    var dbgLocs: Vector<string>          /* "偏移|文件下标|行号" */
    var curFileIdx: int = 0

    init(file: string, lines: Vector<string>, bag: DiagBag) {
        this.file = file
        this.lines = lines
        this.bag = bag
        this.w = new CoffWriter()
        /* 节特征：代码 / 只读数据 / 可写数据 */
        this.text = this.w.addSec(".text", 0x60000020)
        this.rdata = this.w.addSec(".rdata", 0x40000040)
        this.data = this.w.addSec(".data", 0xC0000040)
        this.cur = this.text
        this.labels = new Map<string, string>()
        this.globals = new Map<string, int>()
        this.fixups = []
        this.code = new Buffer()
        this.dbgFiles = []
        this.dbgSyms = []
        this.dbgLocs = []
        this.curFileIdx = -1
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

    b16(v: int): void {
        this.code.writeUint8(v & 255)
        this.code.writeUint8((v >> 8) & 255)
    }

    b32(v: int): void {
        this.code.writeUint8(v & 255)
        this.code.writeUint8((v >> 8) & 255)
        this.code.writeUint8((v >> 16) & 255)
        this.code.writeUint8((v >> 24) & 255)
    }

    b64(v: int): void {
        this.b32(v)
        this.b32(v >> 32)
    }

    /* 把当前指令写入节，返回指令起始偏移 */
    flush(): int {
        var off = this.cur.data.length()
        this.cur.data.appendBytes(this.code, 0, this.code.length())
        this.code.clear()
        return off
    }

    curOff(): int {
        return this.cur.data.length() + this.code.length()
    }

    /* 登记一个占位的 32 位相对引用（随后回填或生成重定位） */
    rel32(name: string): void {
        var off = this.curOff()
        this.b32(0)
        this.fixups.add(new Fixup(this.cur, off, name, 4))
    }

    abs64(name: string): void {
        var off = this.curOff()
        this.b32(0)
        this.b32(0)
        this.fixups.add(new Fixup(this.cur, off, name, 1))
    }

    /* ------------------------------------------------------------ 寄存器 */

    regNum(name: string): int {
        var n = name
        if n.length > 0 && n.charCodeAt(0) == '%' {
            n = n.substring(1, n.length - 1)
        }
        if n == "rax" {
            return 0
        }
        if n == "rcx" {
            return 1
        }
        if n == "rdx" {
            return 2
        }
        if n == "rbx" {
            return 3
        }
        if n == "rsp" {
            return 4
        }
        if n == "rbp" {
            return 5
        }
        if n == "rsi" {
            return 6
        }
        if n == "rdi" {
            return 7
        }
        if n == "r8" {
            return 8
        }
        if n == "r9" {
            return 9
        }
        if n == "r10" {
            return 10
        }
        if n == "r11" {
            return 11
        }
        if n == "r12" {
            return 12
        }
        if n == "r13" {
            return 13
        }
        if n == "r14" {
            return 14
        }
        if n == "r15" {
            return 15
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
        /* 16/32 位写法（同一寄存器的低位视图，访存宽度 2/4 用） */
        if n == "ax" || n == "eax" {
            return 0
        }
        if n == "cx" || n == "ecx" {
            return 1
        }
        if n == "dx" || n == "edx" {
            return 2
        }
        if n == "bx" || n == "ebx" {
            return 3
        }
        if n == "sp" || n == "esp" {
            return 4
        }
        if n == "bp" || n == "ebp" {
            return 5
        }
        if n == "si" || n == "esi" {
            return 6
        }
        if n == "di" || n == "edi" {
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

    /* REX 前缀（reg 为 8-15 时置 R 位，rm 为 8-15 时置 B 位） */
    rex(w: bool, reg: int, rm: int): void {
        var v = 0x40
        if w {
            v = v + 8
        }
        if reg >= 8 {
            v = v + 4
        }
        if rm >= 8 {
            v = v + 1
        }
        if v != 0x40 {
            this.b8(v)
        }
    }

    /* 带索引寄存器（SIB）的 REX：index 为 8-15 时置 X 位 */
    rex3(w: bool, reg: int, index: int, base: int): void {
        var v = 0x40
        if w {
            v = v + 8
        }
        if reg >= 8 {
            v = v + 4
        }
        if index >= 8 {
            v = v + 2
        }
        if base >= 8 {
            v = v + 1
        }
        if v != 0x40 {
            this.b8(v)
        }
    }

    modrm(mod: int, reg: int, rm: int): void {
        this.b8((mod << 6) | ((reg & 7) << 3) | (rm & 7))
    }

    /* 内存操作数：base 寄存器 + disp32（rsp/r12 需要 SIB） */
    memOperand(reg: int, base: int, disp: int): void {
        if (base == 4 || base == 12) {
            this.modrm(2, reg, 4)
            this.b8(0x24)
            this.b32(disp)
            return
        }
        if disp == 0 && (base & 7) != 5 {
            this.modrm(0, reg, base)
            return
        }
        this.modrm(2, reg, base)
        this.b32(disp)
    }

    /* 内存操作数：base + index（比例 1）+ disp32 */
    memOperandIdx(reg: int, base: int, index: int, disp: int): void {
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

    immValue(s: string): int {
        return strconv.atoi(s.substring(1, s.length - 1))
    }

    isMem(s: string): bool {
        var i = 0
        while i < s.length {
            if s.charCodeAt(i) == '(' {
                return true
            }
            i += 1
        }
        return false
    }

    /* 内存操作数的位移部分：off(%base) */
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

    /* 内存操作数的基址寄存器名：off(%base) 或 off(%base,%index) 的第一个 */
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

    /* 是否带索引寄存器：(%base,%index) */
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

    /* 索引寄存器名：(%base,%index) */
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

    /* ------------------------------------------------------------ 通用编码 */

    /* 整数指令：opcode(reg, rm) 形式，操作数 dst=rm，src=reg */
    encRR(op: int, w: bool, srcReg: int, dstReg: int): void {
        this.rex(w, srcReg, dstReg)
        this.b8(op)
        this.modrm(3, srcReg, dstReg)
    }

    /* 整数指令：rm 为 [base+disp]，reg 为寄存器（mov 的两种方向共用） */
    encMemRM(op: int, srcReg: int, base: int, disp: int): void {
        this.rex(true, srcReg, base)
        this.b8(op)
        this.memOperand(srcReg, base, disp)
    }

    /* ------------------------------------------------------------ 指令 */

    /* movq 的全部形态 */
    movq(a: string, b: string): void {
        /* b 为目的，a 为源（AT&T 顺序） */
        if this.isImm(a) && this.isReg(b) {
            var d = this.regNum(b)
            if (b == "%rax" || d >= 0) {
                this.rex(true, 0, d)
                this.b8(0xB8 + (d & 7))
                var v = this.immValue(a)
                this.b64(v)
                return
            }
        }
        if this.isImm(a) && this.isMem(b) {
            var base0 = this.regNum(this.memBase(b))
            var disp0 = this.memDisp(b)
            this.rex(true, 0, base0)
            this.b8(0xC7)
            this.memOperand(0, base0, disp0)
            this.b32(this.immValue(a))
            return
        }
        if this.isMem(a) && this.isReg(b) {
            var d1 = this.regNum(b)
            var base1 = this.memBase(a)
            var disp1 = this.memDisp(a)
            if base1 == "%rip" {
                /* sym(%rip)：符号相对内存访问 */
                var sym = a.substring(0, this.parenAt(a))
                this.rex(true, d1, 0)
                this.b8(0x8B)
                this.modrm(0, d1, 5)
                this.rel32(sym)
                return
            }
            if this.hasIndex(a) {
                /* 带索引：SIB 形式 */
                var idx1 = this.regNum(this.memIndexReg(a))
                this.rex3(true, d1, idx1, this.regNum(base1))
                this.b8(0x8B)
                this.memOperandIdx(d1, this.regNum(base1), idx1, disp1)
                return
            }
            this.encMemRM(0x8B, d1, this.regNum(base1), disp1)
            return
        }
        if this.isReg(a) && this.isMem(b) {
            var s1 = this.regNum(a)
            var base2 = this.memBase(b)
            var disp2 = this.memDisp(b)
            if this.hasIndex(b) {
                var idx2 = this.regNum(this.memIndexReg(b))
                this.rex3(true, s1, idx2, this.regNum(base2))
                this.b8(0x89)
                this.memOperandIdx(s1, this.regNum(base2), idx2, disp2)
                return
            }
            this.encMemRM(0x89, s1, this.regNum(base2), disp2)
            return
        }
        if this.isReg(a) && this.isReg(b) {
            this.encRR(0x89, true, this.regNum(a), this.regNum(b))
            return
        }
        this.err("无法编码的 movq 操作数：" + a + " → " + b)
    }

    /* 扩展传送（内存/寄存器 → 64 位寄存器）：
     *   movzbq 0F B6 /r  零扩展 1 字节    movsbq 0F BE /r  符号扩展 1 字节
     *   movzwq 0F B7 /r  零扩展 2 字节    movswq 0F BF /r  符号扩展 2 字节
     *   movslq 63 /r     符号扩展 4 字节（REX.W） */
    movExt(mn: string, a: string, b: string): void {
        var op = 0x63
        var two = false
        if mn == "movzbq" {
            op = 0xB6
            two = true
        } else if mn == "movzwq" {
            op = 0xB7
            two = true
        } else if mn == "movsbq" {
            op = 0xBE
            two = true
        } else if mn == "movswq" {
            op = 0xBF
            two = true
        }
        var d = this.regNum(b)
        if this.isMem(a) {
            var base = this.regNum(this.memBase(a))
            var disp = this.memDisp(a)
            if this.hasIndex(a) {
                var idx = this.regNum(this.memIndexReg(a))
                this.rex3(true, d, idx, base)
                if two {
                    this.b8(0x0F)
                }
                this.b8(op)
                this.memOperandIdx(d, base, idx, disp)
                return
            }
            this.rex(true, d, base)
            if two {
                this.b8(0x0F)
            }
            this.b8(op)
            this.memOperand(d, base, disp)
            return
        }
        var s = this.regNum(a)
        this.rex(true, d, s)
        if two {
            this.b8(0x0F)
        }
        this.b8(op)
        this.modrm(3, d, s)
    }

    parenAt(s: string): int {
        var i = 0
        while i < s.length {
            if s.charCodeAt(i) == '(' {
                return i
            }
            i += 1
        }
        return s.length
    }

    /* leaq off(%rbp), %rax ；leaq sym(%rip), %rax */
    leaq(a: string, b: string): void {
        var d = this.regNum(b)
        var base = this.memBase(a)
        if base == "%rip" {
            var sym = a.substring(0, this.parenAt(a))
            this.rex(true, d, 0)
            this.b8(0x8D)
            this.modrm(0, d, 5)
            this.rel32(sym)
            return
        }
        this.rex(true, d, this.regNum(base))
        this.b8(0x8D)
        this.memOperand(d, this.regNum(base), this.memDisp(a))
    }

    /* movsd：xmm ↔ 内存/寄存器 */
    movsd(a: string, b: string): void {
        if this.isMem(a) {
            var xn = this.xmmNum(b)
            var base = this.memBase(a)
            if base == "%rip" {
                var sym = a.substring(0, this.parenAt(a))
                this.b8(0xF2)
                this.rex(false, xn, 0)
                this.b8(0x0F)
                this.b8(0x10)
                this.modrm(0, xn, 5)
                this.rel32(sym)
                return
            }
            this.b8(0xF2)
            this.rex(false, xn, this.regNum(base))
            this.b8(0x0F)
            this.b8(0x10)
            this.memOperand(xn, this.regNum(base), this.memDisp(a))
            return
        }
        if this.isReg(a) && this.isMem(b) {
            var xs = this.xmmNum(a)
            var base2 = this.memBase(b)
            this.b8(0xF2)
            this.rex(false, xs, this.regNum(base2))
            this.b8(0x0F)
            this.b8(0x11)
            this.memOperand(xs, this.regNum(base2), this.memDisp(b))
            return
        }
        if this.isReg(a) && this.isReg(b) {
            this.b8(0xF2)
            this.rex(false, this.xmmNum(a), this.xmmNum(b))
            this.b8(0x0F)
            this.b8(0x11)
            this.modrm(3, this.xmmNum(a), this.xmmNum(b))
            return
        }
        this.err("无法编码的 movsd 操作数：" + a + " → " + b)
    }

    /* 双操作数整数运算（源在 a） */
    arith(opcode: int, a: string, b: string): void {
        var s = this.regNum(a)
        var d = this.regNum(b)
        if s < 0 || d < 0 {
            this.err("算术指令需要寄存器操作数：" + a + " → " + b)
            return
        }
        this.encRR(opcode, true, s, d)
    }

    /* 立即数与 %rsp 的加减（帧分配/回收） */
    arithImm(opcode: int, imm: int, b: string): void {
        var d = this.regNum(b)
        this.rex(true, 0, d)
        this.b8(0x81)
        this.modrm(3, opcode, d)
        this.b32(imm)
    }

    /* 64 位比较 */
    cmp(a: string, b: string): void {
        this.arith(0x39, a, b)
    }

    testq(a: string, b: string): void {
        this.arith(0x85, a, b)
    }

    /* imulq 是 0F AF /r（reg=目的） */
    imulq(a: string, b: string): void {
        var s = this.regNum(a)
        var d = this.regNum(b)
        this.rex(true, d, s)
        this.b8(0x0F)
        this.b8(0xAF)
        this.modrm(3, d, s)
    }

    /* 移位：%cl 为移位量（D3 /ext） */
    shift(ext: int, a: string, b: string): void {
        var d = this.regNum(b)
        this.rex(true, 0, d)
        this.b8(0xD3)
        this.modrm(3, ext, d)
    }

    /* 单目：F7 /ext */
    unary(ext: int, a: string): void {
        var d = this.regNum(a)
        this.rex(true, 0, d)
        this.b8(0xF7)
        this.modrm(3, ext, d)
    }

    /* 条件码：setcc %al */
    setcc(code: int, a: string): void {
        var d = this.regNum(a)
        this.b8(0x0F)
        this.b8(0x90 + code)
        this.modrm(3, 0, d)
    }

    /* jcc rel32 */
    jcc(code: int, l: string): void {
        this.b8(0x0F)
        this.b8(0x80 + code)
        this.rel32(l)
    }

    /* 双精度 SSE 运算（F2 0F xx /r）：AT&T 顺序是"源, 目的"，
     * 机器码里 reg 域放目的、rm 域放源 */
    sse(op: int, a: string, b: string): void {
        var s = this.xmmNum(a)
        var d = this.xmmNum(b)
        this.b8(0xF2)
        this.rex(false, d, s)
        this.b8(0x0F)
        this.b8(op)
        this.modrm(3, d, s)
    }

    /* 无前缀 SSE（66 0F xx /r） */
    sse66(op: int, a: string, b: string): void {
        var s = this.xmmNum(a)
        var d = this.xmmNum(b)
        this.b8(0x66)
        this.rex(false, d, s)
        this.b8(0x0F)
        this.b8(op)
        this.modrm(3, d, s)
    }

    /* 条件码编号：与 x86 jcc/setcc 编码一致 */
    ccCode(op: string): int {
        if op == "e" || op == "==" || op == "z" {
            return 4
        }
        if op == "ne" || op == "!=" || op == "nz" {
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

    /* 解析一行；成功返回 true */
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
                this.comment(ln)
            } else if ln.charCodeAt(ln.length - 1) == ':' {
                /* 标签行优先判断（.Lstr0: 也以 '.' 开头） */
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
        /* 代码符号进调试符号表 */
        if this.cur == this.text && (name.startsWith("_YI_F_") || name.startsWith("_YI_T_") ||
                                     name.startsWith("_YI_M_")) {
            this.dbgSyms.add(name + " " + (string)this.curOff())
            if this.curFileIdx >= 0 {
                this.dbgLocs.add((string)this.curOff() + " " + (string)this.curFileIdx + " 1")
            }
        }
    }

    /* # 注释行：#loc <行号> 记录位置映射，其余忽略 */
    comment(ln: string): void {
        if !ln.startsWith("#loc ") {
            return
        }
        var txt = this.trim(ln.substring(5, ln.length - 5))
        if txt.length == 0 || this.cur != this.text || this.curFileIdx < 0 {
            return
        }
        var line = 0
        var i = 0
        while i < txt.length {
            var ch = txt.charCodeAt(i)
            if ch < '0' || ch > '9' {
                return
            }
            line = line * 10 + (ch - 48)
            i += 1
        }
        this.dbgLocs.add((string)this.curOff() + " " + (string)this.curFileIdx + " " + (string)line)
    }

    /* 写调试信息旁文件（偏移相对本单元 .text，由链接阶段叠加到最终地址）：
     *   # YI DEBUG 1 / TEXTLEN n / FILE i path / SYM name offset / LINE offset file line */
    writeDbg(path: string): void {
        /* 行号表在自举规模下可达几十万条：先收集成行数组，再二分拼接分块写盘 */
        var lines: Vector<string> = []
        lines.add("# YI DEBUG 1")
        lines.add("TEXTLEN " + (string)this.text.data.length())
        var i = 0
        while i < this.dbgFiles.length {
            lines.add("FILE " + (string)i + " " + this.dbgFiles[i])
            i += 1
        }
        for e in this.dbgSyms {
            lines.add("SYM " + e)
        }
        for e2 in this.dbgLocs {
            lines.add("LINE " + e2)
        }
        writeLinesBatched(path, lines)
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
        /* .file "路径"：登记调试文件表 */
        if ln.startsWith(".file") {
            var fp = this.trim(ln.substring(5, ln.length - 5))
            if fp.length > 2 && fp.charCodeAt(0) == '"' {
                fp = fp.substring(1, fp.length - 2)
            }
            var fi = 0
            var seen = -1
            while fi < this.dbgFiles.length {
                if this.dbgFiles[fi] == fp {
                    seen = fi
                }
                fi += 1
            }
            if seen < 0 {
                seen = this.dbgFiles.length
                this.dbgFiles.add(fp)
            }
            this.curFileIdx = seen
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
        if ln.startsWith(".quad") {
            var v = this.trim(ln.substring(5, ln.length - 5))
            if this.isNumber(v) {
                this.cur.data.writeUint32LE(strconv.atoi(v) & 0xFFFFFFFF)
                this.cur.data.writeUint32LE((strconv.atoi(v) >> 32) & 0xFFFFFFFF)
            } else {
                var off = this.cur.data.length()
                this.cur.data.writeUint32LE(0)
                this.cur.data.writeUint32LE(0)
                this.fixups.add(new Fixup(this.cur, off, v, 1))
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
            var raw = this.trim(ln.substring(p2, ln.length - p2))
            this.emitString(raw)
            return
        }
        if ln.startsWith(".byte") {
            var t2 = this.trim(ln.substring(5, ln.length - 5))
            this.cur.data.writeUint8(strconv.atoi(t2) & 255)
            return
        }
        /* 其余指示（.def/.type/.scl/.endef 等）忽略 */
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

    /* 写入 .asciz 的字符串内容（解析 \" \\ \n \t \r 转义） */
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

    /* 拆分操作数（按逗号，注意括号内不拆） */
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

        if mn == "pushq" {
            this.b8(0x50 + this.regNum(ops[0]))
            this.flush()
            return
        }
        if mn == "leave" {
            this.b8(0xC9)
            this.flush()
            return
        }
        if mn == "ret" {
            this.b8(0xC3)
            this.flush()
            return
        }
        if mn == "syscall" {
            /* Linux 系统调用：0F 05 */
            this.b8(0x0F)
            this.b8(0x05)
            this.flush()
            return
        }
        if mn == "cqto" || mn == "cltd" {
            this.b8(0x48)
            this.b8(0x99)
            this.flush()
            return
        }
        if mn == "movq" {
            this.movq(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "movsd" {
            this.movsd(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "leaq" {
            this.leaq(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "addq" {
            if this.isImm(ops[0]) {
                this.arithImm(0, this.immValue(ops[0]), ops[1])
            } else {
                this.arith(0x01, ops[0], ops[1])
            }
            this.flush()
            return
        }
        if mn == "subq" {
            if this.isImm(ops[0]) {
                this.arithImm(5, this.immValue(ops[0]), ops[1])
            } else {
                this.arith(0x29, ops[0], ops[1])
            }
            this.flush()
            return
        }
        if mn == "andq" {
            this.arith(0x21, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "orq" {
            this.arith(0x09, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "xorq" {
            this.arith(0x31, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "imulq" {
            this.imulq(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "cmpq" {
            this.cmp(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "testq" {
            this.testq(ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "shlq" {
            this.shift(4, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "sarq" || mn == "shrq" {
            this.shift(7, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "negq" {
            this.unary(3, ops[0])
            this.flush()
            return
        }
        if mn == "notq" {
            this.unary(2, ops[0])
            this.flush()
            return
        }
        if mn == "idivq" {
            this.unary(7, ops[0])
            this.flush()
            return
        }
        if mn == "movzbq" || mn == "movzwq" || mn == "movsbq" || mn == "movswq" ||
           mn == "movslq" {
            this.movExt(mn, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "movw" {
            /* movw %dx, off(%base)：16 位写（0x66 操作数大小前缀） */
            var sw = this.regNum(ops[0])
            var bw = this.regNum(this.memBase(ops[1]))
            var dw2 = this.memDisp(ops[1])
            this.b8(0x66)
            this.rex(false, sw, bw)
            this.b8(0x89)
            this.memOperand(sw, bw, dw2)
            this.flush()
            return
        }
        if mn == "movl" {
            /* movl off(%base), %eax（零扩展） / movl %edx, off(%base) */
            if this.isMem(ops[0]) {
                var dl4 = this.regNum(ops[1])
                var bl4 = this.regNum(this.memBase(ops[0]))
                var dp4 = this.memDisp(ops[0])
                this.rex(false, dl4, bl4)
                this.b8(0x8B)
                this.memOperand(dl4, bl4, dp4)
                this.flush()
                return
            }
            var sl4 = this.regNum(ops[0])
            var bl5 = this.regNum(this.memBase(ops[1]))
            var dp5 = this.memDisp(ops[1])
            this.rex(false, sl4, bl5)
            this.b8(0x89)
            this.memOperand(sl4, bl5, dp5)
            this.flush()
            return
        }
        if mn == "movb" {
            /* movb %dl, off(%base,%index)：写 1 字节 */
            var sb = this.regNum(ops[0])
            if this.isMem(ops[1]) {
                var bb = this.regNum(this.memBase(ops[1]))
                var db = this.memDisp(ops[1])
                if this.hasIndex(ops[1]) {
                    var ib = this.regNum(this.memIndexReg(ops[1]))
                    this.rex3(false, sb, ib, bb)
                    this.b8(0x88)
                    this.memOperandIdx(sb, bb, ib, db)
                } else {
                    this.rex(false, sb, bb)
                    this.b8(0x88)
                    this.memOperand(sb, bb, db)
                }
            }
            this.flush()
            return
        }
        if mn.startsWith("set") {
            this.setcc(this.ccCode(mn.substring(3, mn.length - 3)), ops[0])
            this.flush()
            return
        }
        if mn == "jmp" {
            if ops[0].length > 0 && ops[0].charCodeAt(0) == '*' {
                /* jmp *%rax：间接跳转 */
                var jr = this.regNum(ops[0].substring(1, ops[0].length - 1))
                this.rex(false, 0, jr)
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
        if mn.startsWith("j") && this.ccCode(mn.substring(1, mn.length - 1)) != 4 {
            this.jcc(this.ccCode(mn.substring(1, mn.length - 1)), ops[0])
            this.flush()
            return
        }
        if mn == "je" || mn == "jz" {
            this.jcc(4, ops[0])
            this.flush()
            return
        }
        if mn == "jne" || mn == "jnz" {
            this.jcc(5, ops[0])
            this.flush()
            return
        }
        if mn == "call" {
            if ops[0].length > 0 && ops[0].charCodeAt(0) == '*' {
                /* call *%rax */
                var r = this.regNum(ops[0].substring(1, ops[0].length - 1))
                this.rex(false, 0, r)
                this.b8(0xFF)
                this.modrm(3, 2, r)
            } else {
                this.b8(0xE8)
                this.rel32(ops[0])
            }
            this.flush()
            return
        }
        if mn == "addsd" || mn == "subsd" || mn == "mulsd" || mn == "divsd" {
            var op = 0x58
            if mn == "subsd" {
                op = 0x5C
            } else if mn == "mulsd" {
                op = 0x59
            } else if mn == "divsd" {
                op = 0x5E
            }
            this.sse(op, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "ucomisd" {
            this.sse66(0x2E, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "xorpd" {
            this.sse66(0x57, ops[0], ops[1])
            this.flush()
            return
        }
        if mn == "cvtsi2sdq" || mn == "cvtsi2sd" {
            var s2 = this.regNum(ops[0])
            var d2 = this.xmmNum(ops[1])
            this.b8(0xF2)
            this.rex(true, d2, s2)
            this.b8(0x0F)
            this.b8(0x2A)
            this.modrm(3, d2, s2)
            this.flush()
            return
        }
        if mn == "cvttsd2si" {
            var s3 = this.xmmNum(ops[0])
            var d3 = this.regNum(ops[1])
            this.b8(0xF2)
            this.rex(true, d3, s3)
            this.b8(0x0F)
            this.b8(0x2C)
            this.modrm(3, d3, s3)
            this.flush()
            return
        }
        this.err("不支持的指令 '" + mn + "'")
        this.flush()
    }

    /* ------------------------------------------------------------ 回填 */

    labelSec(n: string): string {
        var v = this.labels[n]
        var i = 0
        while i < v.length {
            if v.charCodeAt(i) == '|' {
                return v.substring(0, i)
            }
            i += 1
        }
        return v
    }

    labelOff(n: string): int {
        var v = this.labels[n]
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
            var kind = f.kind
            if this.labels.has(f.name) {
                var sname = this.labelSec(f.name)
                var soff = this.labelOff(f.name)
                if sname == f.sec.name && kind == 4 {
                    /* 同节相对引用：直接回填 */
                    var delta = soff - (f.off + 4)
                    f.sec.data.setUint32(f.off, delta)
                } else {
                    f.sec.relocs.add(new CoffRel(f.off, f.name, kind))
                }
            } else {
                /* 外部符号：生成重定位，由链接器解析 */
                f.sec.relocs.add(new CoffRel(f.off, f.name, kind))
            }
        }
    }

    buildSymbols(): void {
        /* 外部符号：其它目标文件/运行时库可能引用 */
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
        /* 本地标签：重定位目标需要在符号表里有条目（静态符号） */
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

    /* 目标文件字节 */
    objBytes(): Buffer {
        return this.w.write()
    }
}
