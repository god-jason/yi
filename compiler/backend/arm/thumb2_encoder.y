// ============================================================================
// compiler / backend —— thumb-2（ARMv7E-M / Cortex-M4）指令编码
//
// 定位：与 ArmEncoder（A32）实现同一套发射接口，供 ArmCodeGenerator 复用。
//       Cortex-M4 只有 Thumb/Thumb-2 状态，没有 A32，所以 m4 目标换的是
//       "编码器"，指令选择、栈槽模型、调用约定完全不变。
//
// 为什么用继承而不是复制：ArmCodeGenerator 里有 30 多个 emit* 调用点，
// 抽接口会牵动全部后端文件；Thumb2Encoder 只覆盖"编码"这一层，其余
// （文字池判定、EABI 除法兜底、地址计算）直接沿用父类实现。
//
// 编码约定：
//   * 32 位 Thumb-2 指令按 hw1、hw2 两个半字依次小端写出
//     （与 int32 小端的字节序一致，因此复用父类 emitWord）；
//   * Thumb-2 的非分支指令没有条件码字段，条件执行统一用 IT 块；
//   * 分支/调用的位移相对 PC（当前指令 + 4），而公共接口传进来的是
//     "相对当前指令 + 8"（A32 的约定），所以回填时统一补 4；
//   * 符号地址用 MOVW/MOVT（Thumb-2 有），重定位号 47/48。
// ============================================================================

import "backend" { ByteEmitter }

export class Thumb2Encoder extends ArmEncoder {
    init(emitter: ByteEmitter, cpu: string) {
        super(emitter, cpu)
    }

    /* Thumb-2 有 MOVW/MOVT、有硬件除法，不需要文字池 */
    supportsMovWide(): bool {
        return true
    }

    supportsHardwareDivide(): bool {
        return true
    }

    usesLiteralPool(): bool {
        return false
    }

    /* ------------------------------------------------------------ 基础发射 */

    /* 发一个 16 位半字（Thumb 的 16 位指令） */
    emitHalf(value: int) {
        this.emitter.emitByte(value & 0xFF)
        this.emitter.emitByte((value >> 8) & 0xFF)
    }

    /* 发一条 32 位 Thumb-2 指令（hw1 在前，hw2 在后） */
    emitPair(first: int, second: int) {
        this.emitWord((first & 0xFFFF) | ((second & 0xFFFF) << 16))
    }

    /* IT 块：让紧随其后的 1 条指令按 condition 执行 */
    itBlock(condition: int) {
        this.emitHalf(0xBF00 | ((condition & 15) << 4) | 8)
    }

    /* 12 位 "modified immediate"（i:imm3:imm8 经 ThumbExpandImm 展开；
     * 只覆盖 8 位常量与 0000XY00XY / XY00XY00 / XYXYXYXY 三种拼接形式）
     * 不可编码返回 -1。 */
    encodeThumbImmediate(value: int): int {
        var raw = value & 0xFFFFFFFF
        if raw <= 0xFF {
            return raw
        }
        var low = raw & 0xFF
        if (raw & 0xFF00FF00) == 0 && ((raw >> 16) & 0xFF) == low {
            return 0x0400 | low
        }
        if (raw & 0x00FF00FF) == 0 && ((raw >> 8) & 0xFF) == low {
            return 0x0800 | low
        }
        if ((raw >> 24) & 0xFF) == low && ((raw >> 16) & 0xFF) == low &&
           ((raw >> 8) & 0xFF) == low {
            return 0x0300 | low
        }
        return -1
    }

    /* ------------------------------------------------------------ 数据运算 */

    /* 数据运算（寄存器形式）：统一走 Thumb-2 的 32 位编码 */
    dataRegister(condition: int, opcode: int, set_flags: bool, rn: int,
                 rd: int, rm: int) {
        if condition != ArmCondition.CondAl {
            this.itBlock(condition)
        }
        var base = 0xEA00
        var use_pc = false
        var compare = false
        if opcode == ArmOpcode.OpAdd {
            base = 0xEB00
        } else if opcode == ArmOpcode.OpSub {
            base = 0xEBA0
        } else if opcode == ArmOpcode.OpEor {
            base = 0xEA80
        } else if opcode == ArmOpcode.OpOrr {
            base = 0xEA40
        } else if opcode == ArmOpcode.OpMov {
            base = 0xEA4F
            use_pc = true
        } else if opcode == ArmOpcode.OpMvn {
            base = 0xEA6F
            use_pc = true
        } else if opcode == ArmOpcode.OpCmp {
            base = 0xEBB0
            compare = true
        } else if opcode == 14 {
            /* bic */
            base = 0xEA20
        }
        var first = base
        if !use_pc {
            first = first | (rn & 15)
        }
        if set_flags && !compare {
            first = first | 0x0010
        }
        var second = ((rd & 15) << 8) | (rm & 15)
        if compare {
            second = 0x0F00 | (rm & 15)
        }
        this.emitPair(first, second)
    }

    /* 数据运算（立即数形式）；不可编码返回 false（调用方退化为寄存器形式） */
    dataImmediate(condition: int, opcode: int, set_flags: bool, rn: int,
                  rd: int, value: int): bool {
        var encoded = this.encodeThumbImmediate(value)
        if encoded < 0 {
            return false
        }
        if condition != ArmCondition.CondAl {
            this.itBlock(condition)
        }
        var base = 0xF000
        var use_pc = false
        var compare = false
        if opcode == ArmOpcode.OpAdd {
            base = 0xF100
        } else if opcode == ArmOpcode.OpSub {
            base = 0xF1A0
        } else if opcode == ArmOpcode.OpEor {
            base = 0xF080
        } else if opcode == ArmOpcode.OpOrr {
            base = 0xF040
        } else if opcode == ArmOpcode.OpMov {
            base = 0xF040
            use_pc = true
        } else if opcode == ArmOpcode.OpMvn {
            base = 0xF060
            use_pc = true
        } else if opcode == ArmOpcode.OpCmp {
            base = 0xF1B0
            compare = true
        } else if opcode == 14 {
            /* bic */
            base = 0xF020
        }
        var first = base | (((encoded >> 11) & 1) << 10)
        if use_pc {
            first = first | 0x000F
        } else {
            /* 比较类（cmp/cmn/tst/teq）的 Rn 就是被比较的操作数 */
            first = first | (rn & 15)
        }
        if set_flags && !compare {
            first = first | 0x0010
        }
        var second = (((encoded >> 8) & 7) << 12) | ((rd & 15) << 8) | (encoded & 0xFF)
        if compare {
            second = (((encoded >> 8) & 7) << 12) | 0x0F00 | (encoded & 0xFF)
        }
        this.emitPair(first, second)
        return true
    }

    /* mov Rd, #imm：能进 12 位立即数就一条 MOV.W，否则 movw/movt 展开 */
    movImmediate(rd: int, value: int) {
        if this.dataImmediate(ArmCondition.CondAl, ArmOpcode.OpMov, false, 0, rd, value) {
            return
        }
        this.movUnsigned(rd, value)
    }

    /* MOVW Rd, #imm16（Thumb-2 形式：imm4 在 hw1，i/imm3/imm8 在 hw2） */
    movwImmediate(rd: int, value: int) {
        var imm = value & 0xFFFF
        this.emitPair(0xF240 | (((imm >> 11) & 1) << 10) | ((imm >> 12) & 0xF),
                      (((imm >> 8) & 7) << 12) | ((rd & 15) << 8) | (imm & 0xFF))
    }

    movtImmediate(rd: int, value: int) {
        var imm = value & 0xFFFF
        this.emitPair(0xF2C0 | (((imm >> 11) & 1) << 10) | ((imm >> 12) & 0xF),
                      (((imm >> 8) & 7) << 12) | ((rd & 15) << 8) | (imm & 0xFF))
    }

    /* mov Rd, Rm：r0-r7 之间用 16 位编码；涉及 SP 时退化成 ADD Rd, Rn, #0 */
    movRegister(rd: int, rm: int) {
        if rd == ArmRegister.Sp || rm == ArmRegister.Sp {
            this.emitPair(0xF100 | (rm & 15), (rd & 15) << 8)
            return
        }
        if rd < 8 && rm < 8 {
            this.emitHalf(0x4600 | ((rm & 7) << 3) | (rd & 7))
            return
        }
        this.emitPair(0xEA4F, ((rd & 15) << 8) | (rm & 15))
    }

    /* add Rd, Rn, #imm（imm ≤ 4095 走 T4 的 12 位立即数，超出分段处理） */
    addImmediate(rd: int, rn: int, value: int) {
        var remaining = value
        if remaining < 0 {
            this.subtractImmediate(rd, rn, 0 - remaining)
            return
        }
        while remaining > 4095 {
            this.emitPair(0xF100 | (rn & 15), 0x70FF | ((rd & 15) << 8))
            remaining -= 4095
        }
        if this.dataImmediate(ArmCondition.CondAl, ArmOpcode.OpAdd, false, rn, rd,
                              remaining) {
            return
        }
        this.movUnsigned(ArmRegister.Ip, remaining)
        this.addRegisters(rd, rn, ArmRegister.Ip)
    }

    subtractImmediate(rd: int, rn: int, value: int) {
        var remaining = value
        if remaining < 0 {
            this.addImmediate(rd, rn, 0 - remaining)
            return
        }
        while remaining > 4095 {
            this.emitPair(0xF1A0 | (rn & 15), 0x70FF | ((rd & 15) << 8))
            remaining -= 4095
        }
        if this.dataImmediate(ArmCondition.CondAl, ArmOpcode.OpSub, false, rn, rd,
                              remaining) {
            return
        }
        this.movUnsigned(ArmRegister.Ip, remaining)
        this.subtractRegisters(rd, rn, ArmRegister.Ip)
    }

    /* rsb Rd, Rn, #0 */
    negateRegister(rd: int, rn: int) {
        this.emitPair(0xF1C0 | (rn & 15), (rd & 15) << 8)
    }

    /* mvn Rd, Rm */
    complementRegister(rd: int, rm: int) {
        this.emitPair(0xEA6F, ((rd & 15) << 8) | (rm & 15))
    }

    addRegisters(rd: int, rn: int, rm: int) {
        this.emitPair(0xEB00 | (rn & 15), ((rd & 15) << 8) | (rm & 15))
    }

    subtractRegisters(rd: int, rn: int, rm: int) {
        this.emitPair(0xEBA0 | (rn & 15), ((rd & 15) << 8) | (rm & 15))
    }

    andRegisters(rd: int, rn: int, rm: int) {
        this.emitPair(0xEA00 | (rn & 15), ((rd & 15) << 8) | (rm & 15))
    }

    orRegisters(rd: int, rn: int, rm: int) {
        this.emitPair(0xEA40 | (rn & 15), ((rd & 15) << 8) | (rm & 15))
    }

    exclusiveOrRegisters(rd: int, rn: int, rm: int) {
        this.emitPair(0xEA80 | (rn & 15), ((rd & 15) << 8) | (rm & 15))
    }

    /* mul Rd, Rn, Rm */
    multiply(rd: int, rn: int, rm: int) {
        this.emitPair(0xFB00 | (rn & 15),
                      0xF000 | ((rd & 15) << 8) | (rm & 15))
    }

    /* sdiv Rd, Rn, Rm（Cortex-M4 有硬件整数除法） */
    divideSigned(rd: int, rn: int, rm: int) {
        this.emitPair(0xFB90 | (rn & 15),
                      0xF0F0 | ((rd & 15) << 8) | (rm & 15))
    }

    /* 寄存器控制移位：Rd = Rm <shift> Rs */
    shiftRegister(rd: int, rm: int, shift_register: int, shift_kind: int) {
        var base = 0xFA00
        if shift_kind == ArmShift.ShiftAsr {
            base = 0xFA40
        }
        this.emitPair(base | (rm & 15),
                      0xF000 | ((rd & 15) << 8) | (shift_register & 15))
    }

    /* ------------------------------------------------------------ 比较 */

    compareRegisters(rn: int, rm: int) {
        this.emitPair(0xEBB0 | (rn & 15), 0x0F00 | (rm & 15))
    }

    compareImmediate(rn: int, value: int) {
        var encoded = this.encodeThumbImmediate(value)
        if encoded >= 0 {
            this.emitPair(0xF1B0 | (((encoded >> 11) & 1) << 10) | (rn & 15),
                          (((encoded >> 8) & 7) << 12) | 0x0F00 | (encoded & 0xFF))
            return
        }
        this.movUnsigned(ArmRegister.Ip, value)
        this.emitPair(0xEBB0 | (rn & 15), 0x0F00 | (ArmRegister.Ip & 15))
    }

    /* ------------------------------------------------------------ 访存 */

    /* ldr Rd, [Rn, #offset] */
    loadWord(rd: int, rn: int, offset: int) {
        if offset >= 0 && offset <= 4095 {
            this.emitPair(0xF8D0 | (rn & 15), ((rd & 15) << 12) | offset)
            return
        }
        if offset < 0 && offset >= -255 {
            this.emitPair(0xF850 | (rn & 15), ((rd & 15) << 12) | 0x0C00 | (0 - offset))
            return
        }
        this.addressInIp(rn, offset)
        this.emitPair(0xF8D0 | (ArmRegister.Ip & 15), (rd & 15) << 12)
    }

    /* str Rd, [Rn, #offset] */
    storeWord(rd: int, rn: int, offset: int) {
        if offset >= 0 && offset <= 4095 {
            this.emitPair(0xF8C0 | (rn & 15), ((rd & 15) << 12) | offset)
            return
        }
        if offset < 0 && offset >= -255 {
            this.emitPair(0xF840 | (rn & 15), ((rd & 15) << 12) | 0x0C00 | (0 - offset))
            return
        }
        this.addressInIp(rn, offset)
        this.emitPair(0xF8C0 | (ArmRegister.Ip & 15), (rd & 15) << 12)
    }

    /* push {寄存器集合}：STMDB sp!（32 位形式，覆盖 r0-r11 + LR） */
    pushRegisters(mask: int) {
        var second = mask & 0x0FFF
        if (mask & 0x4000) != 0 {
            second = second | 0x4000
        }
        this.emitPair(0xE92D, second)
    }

    /* pop {寄存器集合}：LDMIA sp!（32 位形式，覆盖 r0-r11 + LR + PC） */
    popRegisters(mask: int) {
        var second = mask & 0x0FFF
        if (mask & 0x4000) != 0 {
            second = second | 0x4000
        }
        if (mask & 0x8000) != 0 {
            second = second | 0x8000
        }
        this.emitPair(0xE8BD, second)
    }

    /* ------------------------------------------------------------ 分支 */

    /* b/b<cond>：32 位形式，位移由 resolveLocalLabels 统一回填 */
    branch(condition: int, label: string) {
        this.fixups.push(new ArmFixup(this.position(), ArmFixupKind.AfkBranch, label))
        if condition == ArmCondition.CondAl {
            this.emitPair(0xF000, 0x9000)
            return
        }
        this.emitPair(0xF000 | ((condition & 15) << 6), 0x8000)
    }

    /* bl symbol：占位值等价于"偏移 -4"，与 GCC 的 R_ARM_THM_CALL 加数约定一致 */
    branchLink(symbol: string) {
        this.fixups.push(new ArmFixup(this.position(), ArmFixupKind.AfkThumbCall, symbol))
        this.emitPair(0xF7FF, 0xDFFF)
    }

    /* 回填分支：delta 按 A32 约定传（目标 - 本指令 - 8），Thumb 的 PC 是
     * 本指令 + 4，因此真实位移 = delta + 4。 */
    patchBranch(position: int, delta: int) {
        var offset = delta + 4
        var word = this.emitter.buffer.getUint32(position)
        var first = word & 0xFFFF
        var second = (word >> 16) & 0xFFFF
        var sign = (offset >> 24) & 1
        var i1 = (offset >> 23) & 1
        var i2 = (offset >> 22) & 1
        var j1 = ((i1 ^ sign) ^ 1) & 1
        var j2 = ((i2 ^ sign) ^ 1) & 1
        var imm11 = (offset >> 1) & 0x7FF
        if (second & 0xF800) == 0x8000 {
            /* 条件分支（B<c> T3）：位移按 S:J2:J1:imm6:imm11:0 直接拼，
             * 不做 B.W/BL 那种 J 位取反，且 J1/J2 在 hw2 里的位置与位序相反 */
            first = (first & 0xFBC0) | (((offset >> 20) & 1) << 10) |
                    ((offset >> 12) & 0x3F)
            second = 0x8000 | (((offset >> 19) & 1) << 11) |
                     (((offset >> 18) & 1) << 13) | imm11
            this.emitter.buffer.setUint32(position, first | (second << 16))
            return
        }
        /* b.w / bl：hw1 = S:imm10（偏移 bit24-12） */
        first = (first & 0xF800) | (sign << 10) | ((offset >> 12) & 0x3FF)
        second = (second & 0xD000) | (j1 << 13) | (j2 << 11) | imm11
        this.emitter.buffer.setUint32(position, first | (second << 16))
    }

    /* movw Rd, #:lower16:symbol → R_ARM_THM_MOVW_ABS_NC */
    movwSymbol(rd: int, symbol: string) {
        this.fixups.push(new ArmFixup(this.position(), ArmFixupKind.AfkThumbMovw, symbol))
        this.emitPair(0xF240, (rd & 15) << 8)
    }

    /* movt Rd, #:upper16:symbol → R_ARM_THM_MOVT_ABS */
    movtSymbol(rd: int, symbol: string) {
        this.fixups.push(new ArmFixup(this.position(), ArmFixupKind.AfkThumbMovt, symbol))
        this.emitPair(0xF2C0, (rd & 15) << 8)
    }

    /* 回填 movw/movt 的 16 位立即数（imm4 在 hw1，i 在 hw1 bit10，imm3/imm8 在 hw2） */
    patchMovHalf(position: int, half: int) {
        var word = this.emitter.buffer.getUint32(position)
        var first = word & 0xFFFF
        var second = (word >> 16) & 0xFFFF
        var imm16 = half & 0xFFFF
        first = (first & 0xFBFF) | (((imm16 >> 11) & 1) << 10) | ((imm16 >> 12) & 0xF)
        second = (second & 0x0F00) | (((imm16 >> 8) & 7) << 12) | (imm16 & 0xFF)
        this.emitter.buffer.setUint32(position, first | (second << 16))
    }
}
