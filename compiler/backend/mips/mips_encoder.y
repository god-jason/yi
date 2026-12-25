// ============================================================================
// compiler / backend —— mips（mips32 r2 / mips64 r2，小端）指令编码器
//
// 覆盖 MipsCodeGenerator 与手写汇编器用到的整数指令：
//   算术：addu / subu / and / or / xor / nor / slt / sltu / mul（mult+mflo）
//   立即数：addiu / sltiu / andi / ori / xori / lui
//   移位：sll / srl / sra / sllv / srlv / srav（mips64 用 d 前缀版本）
//   乘除：mult / multu / div / divu / mfhi / mflo（mips64 用 d 前缀版本）
//   访存：lw / sw（mips32）、ld / sd / lwu（mips64）、lb / lbu / lh / lhu / sb / sh
//   控制：beq / bne / beqz / bnez / blez / bgtz / bltz / bgez / j / jal / jr / jalr
//
// 两处结构性差异（32 位 o32 与 64 位 n64）都在这一层吸收：
//   * 字长：4 / 8 字节，指针与整数同宽；
//   * 64 位算术：addu → daddu、addiu → daddiu、sll → dsll、div → ddiv ……
//   调用约定只差实参寄存器个数（o32 用 a0-a3，n64 用 a0-a7），由代码生成器处理。
//
// MIPS 有分支延迟槽：分支/跳转后面紧跟着的那条指令一定会执行。
// 本编码器不做出指令调度，调用方（代码生成器/汇编器）负责在延迟槽里放 nop，
// 相关方法都在文档里标注了"需要延迟槽"。
// ============================================================================

/* 通用寄存器编号（o32/n64 通用） */
import "backend" { ByteEmitter }

export enum MipsReg: int {
    Zero = 0,
    At = 1,
    V0 = 2,
    V1 = 3,
    A0 = 4,
    A1 = 5,
    A2 = 6,
    A3 = 7,
    T0 = 8,
    T1 = 9,
    T2 = 10,
    T3 = 11,
    T4 = 12,
    T5 = 13,
    T6 = 14,
    T7 = 15,
    S0 = 16,
    S1 = 17,
    S2 = 18,
    S3 = 19,
    S4 = 20,
    S5 = 21,
    S6 = 22,
    S7 = 23,
    T8 = 24,
    T9 = 25,
    K0 = 26,
    K1 = 27,
    Gp = 28,
    Sp = 29,
    Fp = 30,
    Ra = 31
}

/* MIPS ELF 重定位类型 */
export enum MipsReloc: int {
    RelocNone = 0,
    Reloc32 = 2,
    Reloc26 = 4,
    RelocHi16 = 5,
    RelocLo16 = 6,
    Reloc64 = 18
}

/* 分支/jal 回填种类（代码生成器与汇编器共用） */
export enum MipsFixupKind: int {
    /* beq/bne 一类：I 型 16 位偏移 */
    FxBranch = 0,
    /* b（beq zero,zero）：同样是 I 型 16 位偏移 */
    FxJump = 1,
    /* jal：J 型 26 位字索引，写进 .rel.text 由链接器解析 */
    FxCall = 2
}

export class MipsEncoder {
    var emitter: ByteEmitter
    /* true = mips64（n64），false = mips32（o32） */
    var is64: bool

    init(emitter: ByteEmitter, is64: bool) {
        this.emitter = emitter
        this.is64 = is64
    }

    /* 发射一个 32 位指令字（小端） */
    word(value: int) {
        this.emitter.emitInt32(value)
    }

    /* ------------------------------------------------------------ 编码格式 */

    /* R 型：op | rs | rt | rd | shamt | funct */
    rtype(op: int, rs: int, rt: int, rd: int, shamt: int, funct: int): int {
        return (op << 26) | (rs << 21) | (rt << 16) | (rd << 11) |
               ((shamt & 31) << 6) | funct
    }

    /* I 型：op | rs | rt | imm16 */
    itype(op: int, rs: int, rt: int, imm: int): int {
        return (op << 26) | (rs << 21) | (rt << 16) | (imm & 0xFFFF)
    }

    /* J 型：op | index（26 位字索引） */
    jtype(op: int, index: int): int {
        return (op << 26) | (index & 0x3FFFFFF)
    }

    /* ------------------------------------------------------------ 杂项 */

    nop() {
        this.word(0)
    }

    syscallWord() {
        this.word(0x0000000C)
    }

    breakWord(code: int) {
        this.word((code << 6) | 0x0D)
    }

    /* ------------------------------------------------------------ 算术 */

    /* addu/daddu rd, rs, rt */
    addRegs(rd: int, rs: int, rt: int) {
        var funct = 0x21
        if this.is64 {
            funct = 0x2D
        }
        this.word(this.rtype(0, rs, rt, rd, 0, funct))
    }

    /* subu/dsubu rd, rs, rt */
    subRegs(rd: int, rs: int, rt: int) {
        var funct = 0x23
        if this.is64 {
            funct = 0x2F
        }
        this.word(this.rtype(0, rs, rt, rd, 0, funct))
    }

    /* addiu/daddiu rt, rs, imm16（有符号 16 位） */
    addImmediate(rt: int, rs: int, imm: int) {
        var op = 9
        if this.is64 {
            op = 0x19
        }
        this.word(this.itype(op, rs, rt, imm))
    }

    andRegs(rd: int, rs: int, rt: int) {
        this.word(this.rtype(0, rs, rt, rd, 0, 0x24))
    }

    orRegs(rd: int, rs: int, rt: int) {
        this.word(this.rtype(0, rs, rt, rd, 0, 0x25))
    }

    xorRegs(rd: int, rs: int, rt: int) {
        this.word(this.rtype(0, rs, rt, rd, 0, 0x26))
    }

    /* nor rd, rs, rt（按位取反 = nor rd, rs, zero） */
    norRegs(rd: int, rs: int, rt: int) {
        this.word(this.rtype(0, rs, rt, rd, 0, 0x27))
    }

    sltRegs(rd: int, rs: int, rt: int) {
        this.word(this.rtype(0, rs, rt, rd, 0, 0x2A))
    }

    sltuRegs(rd: int, rs: int, rt: int) {
        this.word(this.rtype(0, rs, rt, rd, 0, 0x2B))
    }

    /* nor rd, rs, zero：按位取反 */
    notReg(rd: int, rs: int) {
        this.norRegs(rd, rs, MipsReg.Zero)
    }

    /* 取负：subu rd, zero, rs */
    negReg(rd: int, rs: int) {
        this.subRegs(rd, MipsReg.Zero, rs)
    }

    moveReg(rd: int, rs: int) {
        this.addRegs(rd, rs, MipsReg.Zero)
    }

    /* ------------------------------------------------------------ 移位 */

    /* sll/dsll rd, rt, shamt（rt 同时是源） */
    shiftLeft(rd: int, rt: int, amount: int) {
        if this.is64 {
            if amount >= 32 {
                this.word(this.rtype(0, 0, rt, rd, amount - 32, 0x3C))
                return
            }
            this.word(this.rtype(0, 0, rt, rd, amount, 0x38))
            return
        }
        this.word(this.rtype(0, 0, rt, rd, amount & 31, 0x00))
    }

    /* srl/dsrl rd, rt, shamt（逻辑右移） */
    shiftRight(rd: int, rt: int, amount: int) {
        if this.is64 {
            if amount >= 32 {
                this.word(this.rtype(0, 0, rt, rd, amount - 32, 0x3E))
                return
            }
            this.word(this.rtype(0, 0, rt, rd, amount, 0x3A))
            return
        }
        this.word(this.rtype(0, 0, rt, rd, amount & 31, 0x02))
    }

    /* sra/dsra rd, rt, shamt（算术右移） */
    shiftArithmetic(rd: int, rt: int, amount: int) {
        if this.is64 {
            if amount >= 32 {
                this.word(this.rtype(0, 0, rt, rd, amount - 32, 0x3F))
                return
            }
            this.word(this.rtype(0, 0, rt, rd, amount, 0x3B))
            return
        }
        this.word(this.rtype(0, 0, rt, rd, amount & 31, 0x03))
    }

    /* sllv/dsllv rd, rt, rs（rs 是移位量） */
    shiftLeftRegs(rd: int, rt: int, rs: int) {
        var funct = 0x04
        if this.is64 {
            funct = 0x14
        }
        this.word(this.rtype(0, rs, rt, rd, 0, funct))
    }

    /* srav/dsrav rd, rt, rs */
    shiftArithmeticRegs(rd: int, rt: int, rs: int) {
        var funct = 0x07
        if this.is64 {
            funct = 0x17
        }
        this.word(this.rtype(0, rs, rt, rd, 0, funct))
    }

    /* srlv/dsrlv rd, rt, rs */
    shiftRightRegs(rd: int, rt: int, rs: int) {
        var funct = 0x06
        if this.is64 {
            funct = 0x16
        }
        this.word(this.rtype(0, rs, rt, rd, 0, funct))
    }

    /* ------------------------------------------------------------ 乘除 */

    /* mult/dmult rs, rt（结果在 HI/LO） */
    multiplyHiLo(rs: int, rt: int) {
        var funct = 0x18
        if this.is64 {
            funct = 0x1C
        }
        this.word(this.rtype(0, rs, rt, 0, 0, funct))
    }

    /* div/ddiv rs, rt */
    divideHiLo(rs: int, rt: int) {
        var funct = 0x1A
        if this.is64 {
            funct = 0x1E
        }
        this.word(this.rtype(0, rs, rt, 0, 0, funct))
    }

    /* mflo rd */
    moveFromLo(rd: int) {
        this.word(this.rtype(0, 0, 0, rd, 0, 0x12))
    }

    /* mfhi rd */
    moveFromHi(rd: int) {
        this.word(this.rtype(0, 0, 0, rd, 0, 0x10))
    }

    /* ------------------------------------------------------------ 访存 */

    /* lw/ld rt, offset(rs)：偏移是 16 位有符号，超范围时调用方先算地址 */
    loadWord(rt: int, rs: int, offset: int) {
        var op = 0x23
        if this.is64 {
            op = 0x37
        }
        this.word(this.itype(op, rs, rt, offset))
    }

    /* sw/sd rt, offset(rs) */
    storeWord(rt: int, rs: int, offset: int) {
        var op = 0x2B
        if this.is64 {
            op = 0x3F
        }
        this.word(this.itype(op, rs, rt, offset))
    }

    loadByte(rt: int, rs: int, offset: int) {
        this.word(this.itype(0x20, rs, rt, offset))
    }

    loadByteUnsigned(rt: int, rs: int, offset: int) {
        this.word(this.itype(0x24, rs, rt, offset))
    }

    loadHalf(rt: int, rs: int, offset: int) {
        this.word(this.itype(0x21, rs, rt, offset))
    }

    loadHalfUnsigned(rt: int, rs: int, offset: int) {
        this.word(this.itype(0x25, rs, rt, offset))
    }

    storeByte(rt: int, rs: int, offset: int) {
        this.word(this.itype(0x28, rs, rt, offset))
    }

    storeHalf(rt: int, rs: int, offset: int) {
        this.word(this.itype(0x29, rs, rt, offset))
    }

    /* lui rt, imm16 */
    loadUpper(rt: int, imm: int) {
        this.word(this.itype(0x0F, 0, rt, imm))
    }

    /* ori rt, rs, imm16 */
    orImmediate(rt: int, rs: int, imm: int) {
        this.word(this.itype(0x0D, rs, rt, imm))
    }

    andImmediate(rt: int, rs: int, imm: int) {
        this.word(this.itype(0x0C, rs, rt, imm))
    }

    xorImmediate(rt: int, rs: int, imm: int) {
        this.word(this.itype(0x0E, rs, rt, imm))
    }

    sltiuImmediate(rt: int, rs: int, imm: int) {
        this.word(this.itype(0x0B, rs, rt, imm))
    }

    /* 常量加载（li）：
     *   mips32：16 位 → 一条 addiu/ori，其余 lui + ori；
     *   mips64：先用 16 位/32 位快路径（lui 的符号扩展正好覆盖负数补码），
     *           再不行就从最高非零 16 位片段开始逐段"dsll 16 + ori"，位模式精确。 */
    loadImm(rt: int, value: int) {
        if !this.is64 {
            if value >= 0 && value <= 0xFFFF {
                this.orImmediate(rt, MipsReg.Zero, value)
                return
            }
            if value >= -32768 && value < 0 {
                this.addImmediate(rt, MipsReg.Zero, value)
                return
            }
            this.loadUpper(rt, (value >> 16) & 0xFFFF)
            this.orImmediate(rt, rt, value & 0xFFFF)
            return
        }
        if value >= -32768 && value <= 32767 {
            this.addImmediate(rt, MipsReg.Zero, value)
            return
        }
        if value >= 0 && value <= 0xFFFF {
            this.orImmediate(rt, MipsReg.Zero, value)
            return
        }
        if value >= 0 && value <= 0x7FFFFFFF {
            this.loadUpper(rt, (value >> 16) & 0xFFFF)
            this.orImmediate(rt, rt, value & 0xFFFF)
            return
        }
        if value >= -2147483648 && value < 0 {
            /* lui 会把 bit31 符号扩展到 64 位，正好是负数补码的高半部分 */
            this.loadUpper(rt, (value >> 16) & 0xFFFF)
            this.orImmediate(rt, rt, value & 0xFFFF)
            return
        }
        var shift = 48
        var started = false
        while shift >= 0 {
            var chunk = (value >> shift) & 0xFFFF
            if !started && chunk == 0 && shift > 0 {
                shift -= 16
                continue
            }
            if !started {
                this.orImmediate(rt, MipsReg.Zero, chunk)
                started = true
            } else {
                this.shiftLeft(rt, rt, 16)
                this.orImmediate(rt, rt, chunk)
            }
            shift -= 16
        }
        if !started {
            this.orImmediate(rt, MipsReg.Zero, 0)
        }
    }

    /* ------------------------------------------------------------ 控制流 */

    /* beq rs, rt, offset（offset 是相对延迟槽的 16 位字偏移） */
    branchEqual(rs: int, rt: int, offset: int) {
        this.word(this.itype(0x04, rs, rt, offset))
    }

    branchNotEqual(rs: int, rt: int, offset: int) {
        this.word(this.itype(0x05, rs, rt, offset))
    }

    branchLessThanZero(rs: int, offset: int) {
        this.word(this.itype(0x01, rs, 0, offset))
    }

    branchGreaterEqualZero(rs: int, offset: int) {
        this.word(this.itype(0x01, rs, 1, offset))
    }

    /* jr rs（需要延迟槽） */
    jumpRegister(rs: int) {
        this.word(this.rtype(0, rs, 0, 0, 0, 0x08))
    }

    /* jalr rd, rs（需要延迟槽） */
    jumpAndLinkRegister(rd: int, rs: int) {
        this.word(this.rtype(0, rs, 0, rd, 0, 0x09))
    }

    /* j index / jal index：26 位字索引，绝对寻址（PC 高 4 位不变） */
    jumpIndex(index: int) {
        this.word(this.jtype(2, index))
    }

    jumpAndLinkIndex(index: int) {
        this.word(this.jtype(3, index))
    }

    /* 取第 index 个实参寄存器（o32：a0-a3；n64：a0-a7） */
    argumentRegister(index: int): int {
        return MipsReg.A0 + index
    }

    /* 实参寄存器个数 */
    argumentRegisterCount(): int {
        if this.is64 {
            return 8
        }
        return 4
    }
}
