// ============================================================================
// compiler / backend —— arm64（AArch64）指令编码器
//
// 定位：只负责"把一条指令拼成 32 位机器字并按小端写出"，不做指令选择。
// 指令选择在 arm64_codegen.y 里（与 x64 的分工一致：
// X64Encoder 只管编码，X64CodeGenerator 负责选指令与栈槽模型）。
//
// 覆盖范围（够当前 MIR 指令集用即可，后续按需扩展）：
//   立即数 movz/movn/movk 展开、adrp + add :lo12:
//   算术 add/sub/and/orr/eor/mul/msub/sdiv/lsl/asr/neg/mvn
//   比较 cmp + cset、分支 b/cbz/cbnz/bl、ret
//   访存 ldr/str（无符号偏移）、ldur/stur（有符号偏移）
//   帧 stp/ldp（前/后索引）
//
// 三个"不在这里解析"的东西：
//   1) 函数内标签的分支（b / cbz / cbnz）：先写 0 位移，等函数体发完
//      再由 resolveLabels() 回填"相对该指令自身"的字节差 / 4；
//   2) 跨符号引用（bl 函数 / adrp+add 取字符串地址）：登记成 ELF 重定位，
//      编号按 AArch64 ELF ABI（见 Arm64RelocKind）；
//   3) 任何跨节布局（.text 与 .rodata 的最终偏移）：由 Arm64ElfWriter 负责。
//
// 寄存器编号约定：直接用 AArch64 编码编号 0-30；31 号在"寄存器"位置是 XZR，
// 在"基址/栈指针"位置是 SP —— 由指令形式决定，调用方必须选对入口。
//
// 为什么用 enum 而不是顶层 const：旧编译器把所有带初始化的全局量都展开进同一个
// 全局初始化函数，全局量一多就会撞上它的临时槽上限（254）；enum 成员是编译期
// 常量，不占运行时全局，因此在自举规模下更安全。
// ============================================================================

/* 通用寄存器（X 视图）；31 号的含义由指令形式决定（XZR 或 SP） */
enum Arm64Reg: int {
    X0 = 0
    X1 = 1
    X2 = 2
    X3 = 3
    X4 = 4
    X5 = 5
    X6 = 6
    X7 = 7
    X8 = 8
    X9 = 9
    X10 = 10
    X11 = 11
    X16 = 16
    X29 = 29
    X30 = 30
    R31 = 31
}

/* 条件码（AArch64 标准编号） */
enum Arm64Cond: int {
    Ceq = 0
    Cne = 1
    Chs = 2
    Clo = 3
    Cge = 10
    Clt = 11
    Cgt = 12
    Cle = 13
}

/* ELF64 / AArch64 重定位类型（与 readelf 打印的名称一一对应） */
enum Arm64RelocKind: int {
    RpageHi21 = 275
    Rlo12 = 277
    Rcall26 = 283
}

/* 分支回填种类（只影响位移位域的位置与宽度） */
enum Arm64FixKind: int {
    Branch26 = 0
    Branch19 = 1
}

/* 一条待回填的函数内分支：目标在函数体内，偏移在 resolveLabels 时算 */
class Arm64BranchFixup {
    /* 指令字在 .text 内的字节偏移 */
    var offset: int = 0
    /* 目标标签名 */
    var name: string = ""
    /* 指令字里除位移位域以外的全部内容（回填时按位或上去） */
    var baseWord: int = 0
    var kind: int = 0

    init(offset: int, name: string, base_word: int, kind: int) {
        this.offset = offset
        this.name = name
        this.baseWord = base_word
        this.kind = kind
    }
}

/* 一条需要链接器处理的重定位（跨符号引用） */
class Arm64Reloc {
    /* 指令字在 .text 内的字节偏移 */
    var offset: int = 0
    /* 被引用的符号名（函数名 / .rodata 字符串标签 / 外部导入名） */
    var name: string = ""
    var kind: int = 0

    init(offset: int, name: string, kind: int) {
        this.offset = offset
        this.name = name
        this.kind = kind
    }
}

class Arm64Encoder {
    var emitter: ByteEmitter
    /* 函数内标签 → .text 内字节偏移 */
    var labels: Map<string, int>
    var branchFixups: Vector<Arm64BranchFixup>
    var relocations: Vector<Arm64Reloc>

    init(emitter: ByteEmitter) {
        this.emitter = emitter
        this.labels = new Map<string, int>()
        this.branchFixups = []
        this.relocations = []
    }

    /* ------------------------------------------------------------ 基础 */

    position(): int {
        return this.emitter.position()
    }

    emitWord(value: int): void {
        this.emitter.emitInt32(value)
    }

    bindLabel(name: string): void {
        this.labels.set(name, this.emitter.position())
    }

    labelOffset(name: string): int {
        if this.labels.has(name) {
            return this.labels[name]
        }
        return -1
    }

    /* 三寄存器形式：word = base | Rm<<16 | Rn<<5 | Rd */
    emitRegReg(base: int, rd: int, rn: int, rm: int): void {
        this.emitWord(base | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31))
    }

    /* 两寄存器形式（Rn 固定 XZR）：word = base | Rm<<16 | Rd */
    emitRegOnly(base: int, rd: int, rm: int): void {
        this.emitWord(base | ((rm & 31) << 16) | (rd & 31))
    }

    /* ------------------------------------------------------------ 立即数 */

    /* MOVZ Rd, #imm16, lsl #(16*hw) */
    movz(rd: int, imm16: int, hw: int): void {
        this.emitWord(0xD2800000 | ((hw & 3) << 21) | ((imm16 & 0xFFFF) << 5) | (rd & 31))
    }

    /* MOVK Rd, #imm16, lsl #(16*hw)：只改 16 位半字，其余位保持 */
    movk(rd: int, imm16: int, hw: int): void {
        this.emitWord(0xF2800000 | ((hw & 3) << 21) | ((imm16 & 0xFFFF) << 5) | (rd & 31))
    }

    /* MOVN Rd, #imm16, lsl #(16*hw)：Rd = ~(imm16 << (16*hw)) */
    movn(rd: int, imm16: int, hw: int): void {
        this.emitWord(0x92800000 | ((hw & 3) << 21) | ((imm16 & 0xFFFF) << 5) | (rd & 31))
    }

    /* 任意 64 位立即数：movz + 最多 3 条 movk。
     * 两条"一条指令搞定"的特殊情形先短路，减少常量密集处的代码体积：
     *   [0, 0xFFFF]      → movz
     *   [-0x10000, -1]   → movn（按补码 ~x 展开） */
    movRegImm(rd: int, value: int): void {
        if value >= 0 && value <= 0xFFFF {
            this.movz(rd, value, 0)
            return
        }
        if value < 0 {
            var complement = 0 - value - 1
            if complement <= 0xFFFF {
                this.movn(rd, complement, 0)
                return
            }
        }
        this.movz(rd, value & 0xFFFF, 0)
        if ((value >> 16) & 0xFFFF) != 0 {
            this.movk(rd, (value >> 16) & 0xFFFF, 1)
        }
        if ((value >> 32) & 0xFFFF) != 0 {
            this.movk(rd, (value >> 32) & 0xFFFF, 2)
        }
        if ((value >> 48) & 0xFFFF) != 0 {
            this.movk(rd, (value >> 48) & 0xFFFF, 3)
        }
    }

    /* ------------------------------------------------------------ 算术/逻辑 */

    /* ADD Xd, Xn, Xm */
    addReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0x8B000000, rd, rn, rm)
    }

    /* ADD Xd, Xn, #imm12（imm ∈ [0,4095]） */
    addImm(rd: int, rn: int, imm: int): void {
        this.emitWord(0x91000000 | ((imm & 4095) << 10) | ((rn & 31) << 5) | (rd & 31))
    }

    /* SUB Xd, Xn, Xm */
    subReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0xCB000000, rd, rn, rm)
    }

    /* SUB Xd, Xn, #imm12 */
    subImm(rd: int, rn: int, imm: int): void {
        this.emitWord(0xD1000000 | ((imm & 4095) << 10) | ((rn & 31) << 5) | (rd & 31))
    }

    andReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0x8A000000, rd, rn, rm)
    }

    orrReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0xAA000000, rd, rn, rm)
    }

    eorReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0xCA000000, rd, rn, rm)
    }

    /* MUL Xd, Xn, Xm（MADD 的 Ra = XZR 形式） */
    mulReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0x9B007C00, rd, rn, rm)
    }

    /* SDIV Xd, Xn, Xm */
    sdivReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0x9AC00C00, rd, rn, rm)
    }

    /* MSUB Xd, Xn, Xm, Xa：Xd = Xa - Xn * Xm（取模用） */
    msubReg(rd: int, rn: int, rm: int, ra: int): void {
        this.emitWord(0x9B008000 | ((rm & 31) << 16) | ((ra & 31) << 10) |
                      ((rn & 31) << 5) | (rd & 31))
    }

    lslReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0x9AC02000, rd, rn, rm)
    }

    /* ASR：算术右移（整数除法语义，与 x64 的 sar 对应） */
    asrReg(rd: int, rn: int, rm: int): void {
        this.emitRegReg(0x9AC02800, rd, rn, rm)
    }

    /* NEG Xd, Xm（SUB Xd, XZR, Xm） */
    negReg(rd: int, rm: int): void {
        this.emitRegOnly(0xCB0003E0, rd, rm)
    }

    /* MVN Xd, Xm（ORN Xd, XZR, Xm）：按位取反 */
    mvnReg(rd: int, rm: int): void {
        this.emitRegOnly(0xAA2003E0, rd, rm)
    }

    /* MOV Xd, Xm（ORR Xd, XZR, Xm）；不处理 SP，SP 相关传送用 addImm(rd, rn, 0) */
    movRegReg(rd: int, rm: int): void {
        this.emitRegOnly(0xAA0003E0, rd, rm)
    }

    /* CMP Xn, Xm（SUBS XZR, Xn, Xm） */
    cmpReg(rn: int, rm: int): void {
        this.emitWord(0xEB00001F | ((rm & 31) << 16) | ((rn & 31) << 5))
    }

    /* CMP Xn, #imm12（SUBS XZR, Xn, #imm12） */
    cmpImm(rn: int, imm: int): void {
        this.emitWord(0xF100001F | ((imm & 4095) << 10) | ((rn & 31) << 5))
    }

    /* CSET Xd, cond：条件成立置 1，否则 0（CSINC + 取反条件） */
    csetReg(rd: int, cond: int): void {
        this.emitWord(0x9A9F07E0 | (((cond ^ 1) & 15) << 12) | (rd & 31))
    }

    /* ------------------------------------------------------------ 访存 */

    /* LDR Xt, [Xn, #byteOffset]：无符号偏移形式，要求 8 对齐、0..32760 */
    load64(rt: int, rn: int, byte_offset: int): void {
        this.emitWord(0xF9400000 | (((byte_offset / 8) & 4095) << 10) |
                      ((rn & 31) << 5) | (rt & 31))
    }

    /* STR Xt, [Xn, #byteOffset]：无符号偏移形式，要求 8 对齐、0..32760 */
    store64(rt: int, rn: int, byte_offset: int): void {
        this.emitWord(0xF9000000 | (((byte_offset / 8) & 4095) << 10) |
                      ((rn & 31) << 5) | (rt & 31))
    }

    /* LDUR Xt, [Xn, #byteOffset]：有符号 9 位偏移，-256..255（栈槽访问主力） */
    load64Unscaled(rt: int, rn: int, byte_offset: int): void {
        this.emitWord(0xF8400000 | ((byte_offset & 511) << 12) |
                      ((rn & 31) << 5) | (rt & 31))
    }

    /* STUR Xt, [Xn, #byteOffset]：有符号 9 位偏移，-256..255 */
    store64Unscaled(rt: int, rn: int, byte_offset: int): void {
        this.emitWord(0xF8000000 | ((byte_offset & 511) << 12) |
                      ((rn & 31) << 5) | (rt & 31))
    }

    /* ------------------------------------------------------------ 帧 */

    /* stp x29, x30, [sp, #-16]! —— 保存帧指针与返回地址，同时下移栈指针 */
    pushFrame(): void {
        /* imm7 = -16/8 = -2 → 低 7 位 0x7E */
        this.emitWord(0xA9800000 | (0x7E << 15) | (Arm64Reg.X30 << 10) |
                      (Arm64Reg.R31 << 5) | Arm64Reg.X29)
    }

    /* ldp x29, x30, [sp], #16 —— 恢复帧指针与返回地址，同时上移栈指针 */
    popFrame(): void {
        /* imm7 = 16/8 = 2 */
        this.emitWord(0xA8C00000 | (2 << 15) | (Arm64Reg.X30 << 10) |
                      (Arm64Reg.R31 << 5) | Arm64Reg.X29)
    }

    /* mov x29, sp（ADD x29, sp, #0） */
    movFpFromSp(): void {
        this.addImm(Arm64Reg.X29, Arm64Reg.R31, 0)
    }

    /* mov sp, x29（ADD sp, x29, #0） */
    movSpFromFp(): void {
        this.addImm(Arm64Reg.R31, Arm64Reg.X29, 0)
    }

    /* ret */
    ret(): void {
        this.emitWord(0xD65F03C0)
    }

    /* ------------------------------------------------------------ 分支与符号 */

    /* b label：函数内标签，位移留待回填 */
    b(label: string): void {
        var at = this.emitter.position()
        this.emitWord(0x14000000)
        this.branchFixups.add(new Arm64BranchFixup(at, label, 0x14000000,
                                                  Arm64FixKind.Branch26))
    }

    /* cbz Xt, label（64 位） */
    cbz(rt: int, label: string): void {
        var base_word = 0xB4000000 | (rt & 31)
        var at = this.emitter.position()
        this.emitWord(base_word)
        this.branchFixups.add(new Arm64BranchFixup(at, label, base_word,
                                                   Arm64FixKind.Branch19))
    }

    /* cbnz Xt, label（64 位） */
    cbnz(rt: int, label: string): void {
        var base_word = 0xB5000000 | (rt & 31)
        var at = this.emitter.position()
        this.emitWord(base_word)
        this.branchFixups.add(new Arm64BranchFixup(at, label, base_word,
                                                   Arm64FixKind.Branch19))
    }

    /* bl symbol：调用点，位移由链接器按 R_AARCH64_CALL26 回填 */
    bl(symbol: string): void {
        var at = this.emitter.position()
        this.emitWord(0x94000000)
        this.relocations.add(new Arm64Reloc(at, symbol, Arm64RelocKind.Rcall26))
    }

    /* adrp Xd, symbol：页基址高 21 位，按 R_AARCH64_ADR_PREL_PG_HI21 回填 */
    adrp(rd: int, symbol: string): void {
        var at = this.emitter.position()
        this.emitWord(0x90000000 | (rd & 31))
        this.relocations.add(new Arm64Reloc(at, symbol, Arm64RelocKind.RpageHi21))
    }

    /* add Xd, Xn, :lo12:symbol：页内低 12 位，按 R_AARCH64_ADD_ABS_LO12_NC 回填 */
    addLo12(rd: int, rn: int, symbol: string): void {
        var at = this.emitter.position()
        this.emitWord(0x91000000 | ((rn & 31) << 5) | (rd & 31))
        this.relocations.add(new Arm64Reloc(at, symbol, Arm64RelocKind.Rlo12))
    }

    /* ------------------------------------------------------------ 回填 */

    /* 把函数内标签回填进分支指令；返回未找到的标签个数（由调用方报错）。
     * AArch64 的分支位移以"指令"为单位：imm = (目标偏移 - 该指令偏移) / 4。 */
    resolveLabels(): int {
        var missing = 0
        for fixup in this.branchFixups {
            var target = this.labelOffset(fixup.name)
            if target < 0 {
                missing += 1
                continue
            }
            var delta = (target - fixup.offset) / 4
            var word = fixup.baseWord
            if fixup.kind == Arm64FixKind.Branch26 {
                /* b / bl 的 imm26 位域（位 25-0） */
                word = fixup.baseWord | (delta & 0x3FFFFFF)
            } else {
                /* cbz / cbnz 的 imm19 位域（位 23-5） */
                word = fixup.baseWord | ((delta & 0x7FFFF) << 5)
            }
            this.emitter.patchInt32(fixup.offset, word)
        }
        return missing
    }
}
