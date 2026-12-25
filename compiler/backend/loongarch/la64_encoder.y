// ============================================================================
// compiler / backend —— loongarch（LoongArch64，小端）指令编码器
//
// 指令格式（字段位置与内核 arch/loongarch/include/asm/inst.h 的位域一致）：
//   3R     ：opcode[31:15] | rk[14:10] | rj[9:5] | rd[4:0]
//   2RI12  ：opcode[31:22] | si12[21:10] | rj[9:5] | rd[4:0]
//   2RI5   ：opcode[31:15] | imm5[14:10] | rj[9:5] | rd[4:0]
//   2RI16  ：opcode[31:26] | offs16[25:10] | rj[9:5] | rd[4:0]
//   1RI20  ：opcode[31:25] | imm20[24:5] | rd[4:0]
//   1RI21  ：opcode[31:26] | imm16[25:10] | rj[9:5] | imm5[4:0]
//   I26    ：opcode[31:26] | offs[25:16] | offs[15:0]
//   0RI15  ：opcode[31:15] | imm15[14:0]（syscall / break）
//
// 寄存器号（psABI）：$r0=zero $r1=ra $r2=tp $r3=sp $r4-$r11=a0-a7
// $r12-$r20=t0-t8 $r21 保留 $r22=fp $r23-$r31=s0-s8。
//
// 与 MIPS/RISC-V 不同，LoongArch 没有分支延迟槽，条件分支也直接带 16 位
// （或 21 位）相对偏移，因此控制流编码简单很多。
// ============================================================================

/* 通用寄存器编号 */
import "backend" { ByteEmitter }

export enum La64Reg: int {
    Zero = 0,
    Ra = 1,
    Tp = 2,
    Sp = 3,
    A0 = 4,
    A1 = 5,
    A2 = 6,
    A3 = 7,
    A4 = 8,
    A5 = 9,
    A6 = 10,
    A7 = 11,
    T0 = 12,
    T1 = 13,
    T2 = 14,
    T3 = 15,
    T4 = 16,
    T5 = 17,
    T6 = 18,
    T7 = 19,
    T8 = 20,
    Fp = 22,
    S0 = 23,
    S1 = 24,
    S8 = 31
}

/* opcode 常量（取值来自 LoongArch 指令编码表） */
export enum La64Op3: int {
    /* 3R 组 */
    AddD = 0x21,
    SubD = 0x23,
    Slt = 0x24,
    Sltu = 0x25,
    Nor = 0x28,
    And = 0x29,
    Or = 0x2A,
    Xor = 0x2B,
    SllD = 0x31,
    SrlD = 0x32,
    SraD = 0x33,
    MulD = 0x3B,
    DivD = 0x44,
    ModD = 0x45
}

export enum La64Op12: int {
    /* 2RI12 组 */
    Slti = 0x08,
    Sltui = 0x09,
    AddiD = 0x0B,
    Lu52iD = 0x0C,
    Andi = 0x0D,
    Ori = 0x0E,
    Xori = 0x0F,
    LdB = 0xA0,
    LdH = 0xA1,
    LdW = 0xA2,
    LdD = 0xA3,
    StB = 0xA4,
    StH = 0xA5,
    StW = 0xA6,
    StD = 0xA7,
    LdBu = 0xA8,
    LdHu = 0xA9,
    LdWu = 0xAA
}

export enum La64OpShift: int {
    /* 2RI5 组 */
    SlliW = 0x81,
    SrliW = 0x89,
    SraiW = 0x91,
    SlliD = 0x41,
    SrliD = 0x45,
    SraiD = 0x49
}

export enum La64OpBr: int {
    /* 2RI16 / I26 / 1RI21 组 */
    Beq = 0x16,
    Bne = 0x17,
    Blt = 0x18,
    Bge = 0x19,
    Bltu = 0x1A,
    Bgeu = 0x1B,
    Jirl = 0x13,
    B = 0x14,
    Bl = 0x15,
    Beqz = 0x10,
    Bnez = 0x11
}

export enum La64Op20: int {
    /* 1RI20 组 */
    Lu12iW = 0x0A,
    Lu32iD = 0x0B,
    Pcalau12i = 0x0D,
    Pcaddi = 0x0C,
    Pcaddu12i = 0x0E
}

/* LoongArch ELF 重定位类型（psABI） */
export enum La64Reloc: int {
    RelocNone = 0,
    Reloc32 = 1,
    Reloc64 = 2,
    Reloc16 = 64,
    Reloc21 = 65,
    Reloc26 = 66,
    RelocAbsHi20 = 67,
    RelocAbsLo12 = 68,
    RelocPcalaHi20 = 71,
    RelocPcalaLo12 = 72
}

export class La64Encoder {
    var emitter: ByteEmitter

    init(emitter: ByteEmitter) {
        this.emitter = emitter
    }

    /* 发射一个 32 位指令字（小端） */
    word(value: int) {
        this.emitter.emitInt32(value)
    }

    /* ------------------------------------------------------------ 编码格式 */

    /* 3R：opcode | rk | rj | rd */
    encode3(op: int, rd: int, rj: int, rk: int): int {
        return (op << 15) | ((rk & 31) << 10) | ((rj & 31) << 5) | (rd & 31)
    }

    /* 2RI12：opcode | si12 | rj | rd */
    encode12(op: int, rd: int, rj: int, imm: int): int {
        return (op << 22) | ((imm & 0xFFF) << 10) | ((rj & 31) << 5) | (rd & 31)
    }

    /* 2RI6：opcode[31:16] | imm6[15:10] | rj[9:5] | rd[4:0]（移位立即数指令） */
    encode5(op: int, rd: int, rj: int, imm: int): int {
        return (op << 16) | ((imm & 0x3F) << 10) | ((rj & 31) << 5) | (rd & 31)
    }

    /* 2RI16：opcode | offs16 | rj | rd（offs16 单位是字） */
    encode16(op: int, rj: int, rd: int, word_offset: int): int {
        return (op << 26) | ((word_offset & 0xFFFF) << 10) | ((rj & 31) << 5) | (rd & 31)
    }

    /* I26：26 位字偏移拆成"低 16 位在前、高 10 位在后" */
    encode26(op: int, word_offset: int): int {
        var value = word_offset & 0x3FFFFFF
        return (op << 26) | (value & 0xFFFF) | (((value >> 16) & 0x3FF) << 16)
    }

    /* 1RI20：opcode | imm20 | rd */
    encode20(op: int, rd: int, imm: int): int {
        return (op << 25) | ((imm & 0xFFFFF) << 5) | (rd & 31)
    }

    /* 1RI21：opcode | imm16 | rj | imm5（21 位字偏移） */
    encode21(op: int, rj: int, word_offset: int): int {
        var value = word_offset & 0x1FFFFF
        return (op << 26) | ((value & 0xFFFF) << 10) | ((rj & 31) << 5) |
               ((value >> 16) & 0x1F)
    }

    /* 0RI15：opcode | imm15（syscall / break） */
    encode15(op: int, imm: int): int {
        return (op << 15) | (imm & 0x7FFF)
    }

    /* ------------------------------------------------------------ 杂项 */

    nop() {
        this.word(0x03400000)
    }

    syscallWord(code: int) {
        this.word(this.encode15(0x56, code))
    }

    breakWord(code: int) {
        this.word(this.encode15(0x54, code))
    }

    /* 返回：jirl zero, ra, 0 */
    returnToRa() {
        this.word(this.encode16(La64OpBr.Jirl, La64Reg.Ra, La64Reg.Zero, 0))
    }

    /* ------------------------------------------------------------ 算术 */

    addRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.AddD, rd, rj, rk))
    }

    subRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.SubD, rd, rj, rk))
    }

    andRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.And, rd, rj, rk))
    }

    orRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.Or, rd, rj, rk))
    }

    xorRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.Xor, rd, rj, rk))
    }

    norRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.Nor, rd, rj, rk))
    }

    sltRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.Slt, rd, rj, rk))
    }

    sltuRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.Sltu, rd, rj, rk))
    }

    mulRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.MulD, rd, rj, rk))
    }

    divRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.DivD, rd, rj, rk))
    }

    modRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.ModD, rd, rj, rk))
    }

    /* addi.d rd, rj, si12 */
    addImmediate(rd: int, rj: int, imm: int) {
        this.word(this.encode12(La64Op12.AddiD, rd, rj, imm))
    }

    /* ori rd, rj, si12（立即数零扩展） */
    orImmediate(rd: int, rj: int, imm: int) {
        this.word(this.encode12(La64Op12.Ori, rd, rj, imm))
    }

    andImmediate(rd: int, rj: int, imm: int) {
        this.word(this.encode12(La64Op12.Andi, rd, rj, imm))
    }

    xorImmediate(rd: int, rj: int, imm: int) {
        this.word(this.encode12(La64Op12.Xori, rd, rj, imm))
    }

    sltiuImmediate(rd: int, rj: int, imm: int) {
        this.word(this.encode12(La64Op12.Sltui, rd, rj, imm))
    }

    /* lu12i.w rd, si20 */
    loadUpper(rd: int, imm: int) {
        this.word(this.encode20(La64Op20.Lu12iW, rd, imm))
    }

    /* ------------------------------------------------------------ 移位 */

    shiftLeftRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.SllD, rd, rj, rk))
    }

    shiftRightRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.SrlD, rd, rj, rk))
    }

    shiftArithRegs(rd: int, rj: int, rk: int) {
        this.word(this.encode3(La64Op3.SraD, rd, rj, rk))
    }

    shiftLeftImm(rd: int, rj: int, amount: int) {
        this.word(this.encode5(La64OpShift.SlliD, rd, rj, amount))
    }

    shiftRightImm(rd: int, rj: int, amount: int) {
        this.word(this.encode5(La64OpShift.SrliD, rd, rj, amount))
    }

    shiftArithImm(rd: int, rj: int, amount: int) {
        this.word(this.encode5(La64OpShift.SraiD, rd, rj, amount))
    }

    /* ------------------------------------------------------------ 访存 */

    loadDouble(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.LdD, rd, rj, offset))
    }

    storeDouble(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.StD, rd, rj, offset))
    }

    loadWord(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.LdW, rd, rj, offset))
    }

    storeWord(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.StW, rd, rj, offset))
    }

    loadByte(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.LdB, rd, rj, offset))
    }

    storeByte(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.StB, rd, rj, offset))
    }

    loadByteUnsigned(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.LdBu, rd, rj, offset))
    }

    loadHalf(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.LdH, rd, rj, offset))
    }

    storeHalf(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.StH, rd, rj, offset))
    }

    loadHalfUnsigned(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.LdHu, rd, rj, offset))
    }

    loadWordUnsigned(rd: int, rj: int, offset: int) {
        this.word(this.encode12(La64Op12.LdWu, rd, rj, offset))
    }

    /* ------------------------------------------------------------ 控制流 */

    /* beq rj, rd, offs16（off16 单位是字） */
    branchEqual(rj: int, rd: int, word_offset: int) {
        this.word(this.encode16(La64OpBr.Beq, rj, rd, word_offset))
    }

    branchNotEqual(rj: int, rd: int, word_offset: int) {
        this.word(this.encode16(La64OpBr.Bne, rj, rd, word_offset))
    }

    /* b offs26（单位是字，±128MB） */
    jumpRelative(word_offset: int) {
        this.word(this.encode26(La64OpBr.B, word_offset))
    }

    /* bl offs26：调用（返回地址进 ra） */
    branchLinkRelative(word_offset: int) {
        this.word(this.encode26(La64OpBr.Bl, word_offset))
    }

    /* jirl rd, rj, offs16 */
    jumpRegister(rd: int, rj: int, word_offset: int) {
        this.word(this.encode16(La64OpBr.Jirl, rj, rd, word_offset))
    }

    /* ------------------------------------------------------------ 常量 */

    /* li.d：12 位立即数走一条 addi.d/ori，其余按 12 位片段从高到低拼
     * （ori 的立即数只有 12 位，所以片段宽度必须是 12 而不是 16）。 */
    loadConst(rd: int, value: int) {
        if value >= -2048 && value <= 2047 {
            this.addImmediate(rd, La64Reg.Zero, value)
            return
        }
        if value >= 0 && value <= 0xFFF {
            this.orImmediate(rd, La64Reg.Zero, value)
            return
        }
        var shift = 60
        var started = false
        while shift >= 0 {
            var chunk = (value >> shift) & 0xFFF
            if !started && chunk == 0 && shift > 0 {
                shift -= 12
                continue
            }
            if !started {
                this.orImmediate(rd, La64Reg.Zero, chunk)
                started = true
            } else {
                this.shiftLeftImm(rd, rd, 12)
                this.orImmediate(rd, rd, chunk)
            }
            shift -= 12
        }
        if !started {
            this.orImmediate(rd, La64Reg.Zero, 0)
        }
    }

    /* 形参寄存器个数（a0-a7） */
    argumentRegisterCount(): int {
        return 8
    }

    argumentRegister(index: int): int {
        return La64Reg.A0 + index
    }
}
