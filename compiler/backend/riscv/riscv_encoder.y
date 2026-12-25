// ============================================================================
// compiler / backend —— riscv（RV64）指令编码器
//
// 只覆盖 RiscvCodeGenerator 实际用到的指令（后续按需扩展）：
//   算术：add / sub / mul / div / rem / and / or / xor / sll / sra / slt / sltu
//   立即数：addi / addiw / sltiu / slli / xori / ori / andi / lui / auipc
//   访存：ld / sd（I 型、S 型）
//   控制：jal / jalr / beq / bne（B 型、J 型的偏移由 codegen 在标签确定后回填）
//
// 约定：
//   * 寄存器用 RISC-V 整数寄存器号（0=zero，1=ra，2=sp，8=s0/fp，5..7=t0..t2，10..17=a0..a7）；
//   * 指令字按小端写进 ByteEmitter（与目标文件格式一致）；
//   * 分支/跳转先发"偏移为 0 的基字"，record 下来，等函数体结束再 insertBImm /
//     insertJImm 回填——这样函数内跳转完全在前端解析，不产生重定位。
// ============================================================================

/* 整数寄存器编号（RV64 整数寄存器 x0-x31） */

/* ELF 重定位类型（RISC-V psABI） */

/* 主操作码（低 7 位） */

/* funct3 */


/* 编译期常量集中到 enum：旧编译器会把顶层 const 的初始化展开进同一个
 * 全局初始化函数且不回收临时槽，数量过多会触发 254 上限；
 * enum 成员是编译期常量，不占运行时全局。 */
import "backend" { ByteEmitter }

export var RV_ZERO: int
export var RV_RA: int
export var RV_SP: int
export var RV_T0: int
export var RV_T1: int
export var RV_T2: int
export var RV_S0: int
export var RV_A0: int
export var RV_A1: int
export var RV_A2: int
export var RV_A3: int
export var RV_A4: int
export var RV_A5: int
export var RV_A6: int
export var RV_A7: int
export var RV_RELOC_NONE: int
export var RV_RELOC_32: int
export var RV_RELOC_JAL: int
export var RV_RELOC_CALL: int
export var RV_RELOC_PCREL_HI20: int
export var RV_RELOC_PCREL_LO12_I: int
export var RV_OP_LUI: int
export var RV_OP_AUIPC: int
export var RV_OP_JAL: int
export var RV_OP_JALR: int
export var RV_OP_BRANCH: int
export var RV_OP_LOAD: int
export var RV_OP_STORE: int
export var RV_OP_IMM: int
export var RV_OP_IMM32: int
export var RV_OP_REG: int
export var RV_F3_ADD_SUB: int
export var RV_F3_SLL: int
export var RV_F3_SLT: int
export var RV_F3_SLTU: int
export var RV_F3_XOR: int
export var RV_F3_SRA: int
export var RV_F3_OR: int
export var RV_F3_AND: int
export var RV_F3_DIV: int
export var RV_F3_REM: int
export var RV_F3_DOUBLE: int
export var RV_F3_BRANCH_NE: int

function init() {
    RV_ZERO = 0
    RV_RA = 1
    RV_SP = 2
    RV_T0 = 5
    RV_T1 = 6
    RV_T2 = 7
    RV_S0 = 8
    RV_A0 = 10
    RV_A1 = 11
    RV_A2 = 12
    RV_A3 = 13
    RV_A4 = 14
    RV_A5 = 15
    RV_A6 = 16
    RV_A7 = 17
    RV_RELOC_NONE = 0
    RV_RELOC_32 = 1
    RV_RELOC_JAL = 17
    RV_RELOC_CALL = 18
    RV_RELOC_PCREL_HI20 = 23
    RV_RELOC_PCREL_LO12_I = 24
    RV_OP_LUI = 0x37
    RV_OP_AUIPC = 0x17
    RV_OP_JAL = 0x6F
    RV_OP_JALR = 0x67
    RV_OP_BRANCH = 0x63
    RV_OP_LOAD = 0x03
    RV_OP_STORE = 0x23
    RV_OP_IMM = 0x13
    RV_OP_IMM32 = 0x1B
    RV_OP_REG = 0x33
    RV_F3_ADD_SUB = 0
    RV_F3_SLL = 1
    RV_F3_SLT = 2
    RV_F3_SLTU = 3
    RV_F3_XOR = 4
    RV_F3_SRA = 5
    RV_F3_OR = 6
    RV_F3_AND = 7
    RV_F3_DIV = 4
}

function init() {
    RV_F3_REM = 6
    RV_F3_DOUBLE = 3
    RV_F3_BRANCH_NE = 1
}

export class RiscvEncoder {
    var emitter: ByteEmitter

    init(emitter: ByteEmitter) {
        this.emitter = emitter
    }

    /* 发射一个 32 位指令字（小端） */
    word(value: int) {
        this.emitter.emitInt32(value)
    }

    /* ------------------------------------------------------------ 编码格式 */

    /* R 型：funct7 | rs2 | rs1 | funct3 | rd | opcode */
    encodeR(funct7: int, rs2: int, rs1: int, funct3: int, rd: int, opcode: int): int {
        return (funct7 << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | opcode
    }

    /* I 型：imm[11:0] | rs1 | funct3 | rd | opcode */
    encodeI(imm: int, rs1: int, funct3: int, rd: int, opcode: int): int {
        return ((imm & 4095) << 20) | (rs1 << 15) | (funct3 << 12) | (rd << 7) | opcode
    }

    /* S 型：imm[11:5] | rs2 | rs1 | funct3 | imm[4:0] | opcode */
    encodeS(imm: int, rs2: int, rs1: int, funct3: int, opcode: int): int {
        var low = imm & 31
        var high = (imm >> 5) & 127
        return (high << 25) | (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | (low << 7) | opcode
    }

    /* B 型：先算不含偏移的基字，再把偏移插进去 */
    encodeB(imm: int, rs2: int, rs1: int, funct3: int): int {
        var base = (rs2 << 20) | (rs1 << 15) | (funct3 << 12) | RV_OP_BRANCH
        return this.insertBImm(base, imm)
    }

    /* J 型：先算不含偏移的基字，再把偏移插进去 */
    encodeJ(imm: int, rd: int): int {
        var base = (rd << 7) | RV_OP_JAL
        return this.insertJImm(base, imm)
    }

    /* U 型：imm[31:12] | rd | opcode */
    encodeU(imm20: int, rd: int, opcode: int): int {
        return ((imm20 & 0xFFFFF) << 12) | (rd << 7) | opcode
    }

    /* 把 B 型偏移（字节，相对本条指令）填进基字 */
    insertBImm(base: int, imm: int): int {
        var bit_12 = (imm >> 12) & 1
        var bit_11 = (imm >> 11) & 1
        var bits_10_5 = (imm >> 5) & 63
        var bits_4_1 = (imm >> 1) & 15
        return base | (bit_12 << 31) | (bits_10_5 << 25) | (bits_4_1 << 8) | (bit_11 << 7)
    }

    /* 把 J 型偏移（字节，相对本条指令）填进基字 */
    insertJImm(base: int, imm: int): int {
        var bit_20 = (imm >> 20) & 1
        var bit_11 = (imm >> 11) & 1
        var bits_10_1 = (imm >> 1) & 1023
        var bits_19_12 = (imm >> 12) & 255
        return base | (bit_20 << 31) | (bits_10_1 << 21) | (bit_11 << 20) | (bits_19_12 << 12)
    }

    /* ------------------------------------------------------------ 整数运算 */

    addiImm(rd: int, rs1: int, imm: int) {
        this.word(this.encodeI(imm, rs1, RV_F3_ADD_SUB, rd, RV_OP_IMM))
    }

    addiwImm(rd: int, rs1: int, imm: int) {
        this.word(this.encodeI(imm, rs1, RV_F3_ADD_SUB, rd, RV_OP_IMM32))
    }

    addRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0, rs2, rs1, RV_F3_ADD_SUB, rd, RV_OP_REG))
    }

    subRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0x20, rs2, rs1, RV_F3_ADD_SUB, rd, RV_OP_REG))
    }

    /* M 扩展：乘除取余 */
    mulRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(1, rs2, rs1, RV_F3_ADD_SUB, rd, RV_OP_REG))
    }

    divRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(1, rs2, rs1, RV_F3_DIV, rd, RV_OP_REG))
    }

    remRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(1, rs2, rs1, RV_F3_REM, rd, RV_OP_REG))
    }

    /* 逻辑与移位 */
    andRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0, rs2, rs1, RV_F3_AND, rd, RV_OP_REG))
    }

    orRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0, rs2, rs1, RV_F3_OR, rd, RV_OP_REG))
    }

    xorRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0, rs2, rs1, RV_F3_XOR, rd, RV_OP_REG))
    }

    sllRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0, rs2, rs1, RV_F3_SLL, rd, RV_OP_REG))
    }

    sraRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0x20, rs2, rs1, RV_F3_SRA, rd, RV_OP_REG))
    }

    sllImm(rd: int, rs1: int, shamt: int) {
        this.word(this.encodeI(shamt & 63, rs1, RV_F3_SLL, rd, RV_OP_IMM))
    }

    /* 比较：结果为 0/1 */
    sltRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0, rs2, rs1, RV_F3_SLT, rd, RV_OP_REG))
    }

    sltuRegs(rd: int, rs1: int, rs2: int) {
        this.word(this.encodeR(0, rs2, rs1, RV_F3_SLTU, rd, RV_OP_REG))
    }

    sltiuImm(rd: int, rs1: int, imm: int) {
        this.word(this.encodeI(imm, rs1, RV_F3_SLTU, rd, RV_OP_IMM))
    }

    xoriImm(rd: int, rs1: int, imm: int) {
        this.word(this.encodeI(imm, rs1, RV_F3_XOR, rd, RV_OP_IMM))
    }

    oriImm(rd: int, rs1: int, imm: int) {
        this.word(this.encodeI(imm, rs1, RV_F3_OR, rd, RV_OP_IMM))
    }

    andiImm(rd: int, rs1: int, imm: int) {
        this.word(this.encodeI(imm, rs1, RV_F3_AND, rd, RV_OP_IMM))
    }

    /* ------------------------------------------------------------ 访存 */

    /* ld rd, offset(rs1) */
    loadDouble(rd: int, rs1: int, offset: int) {
        this.word(this.encodeI(offset, rs1, RV_F3_DOUBLE, rd, RV_OP_LOAD))
    }

    /* sd rs2, offset(rs1) */
    storeDouble(rs2: int, rs1: int, offset: int) {
        this.word(this.encodeS(offset, rs2, rs1, RV_F3_DOUBLE, RV_OP_STORE))
    }

    /* ------------------------------------------------------------ 控制流 */

    luiImm(rd: int, imm20: int) {
        this.word(this.encodeU(imm20, rd, RV_OP_LUI))
    }

    auipcImm(rd: int, imm20: int) {
        this.word(this.encodeU(imm20, rd, RV_OP_AUIPC))
    }

    /* jalr rd, offset(rs1) */
    jalrReg(rd: int, rs1: int, offset: int) {
        this.word(this.encodeI(offset, rs1, RV_F3_ADD_SUB, rd, RV_OP_JALR))
    }

    /* ret = jalr zero, 0(ra) */
    ret() {
        this.jalrReg(RV_ZERO, RV_RA, 0)
    }

    /* ------------------------------------------------------------ 伪指令 */

    moveReg(rd: int, rs: int) {
        this.addiImm(rd, rs, 0)
    }

    negReg(rd: int, rs: int) {
        this.subRegs(rd, RV_ZERO, rs)
    }

    /* 按位取反 = 与 -1 异或 */
    notReg(rd: int, rs: int) {
        this.xoriImm(rd, rs, -1)
    }

    /* 常量加载（li）：
     *   * 12 位立即数 → 一条 addi；
     *   * 32 位有符号 → lui + addiw（addiw 会把结果截断并符号扩展到 64 位）；
     *   * 其余 → 从最高有效字节开始，逐字节"左移 8 位 + 或入下一字节"，
     *     位模式与目标常量完全一致（负数高位字节为 0xFF，同样正确）。 */
    loadConst(rd: int, value: int) {
        if value >= -2048 && value <= 2047 {
            this.addiImm(rd, RV_ZERO, value)
            return
        }
        if value >= -2147483648 && value <= 2147483647 {
            var high = (value + 0x800) >> 12
            var low = value - (high << 12)
            this.luiImm(rd, high & 0xFFFFF)
            this.addiwImm(rd, rd, low)
            return
        }
        var shift = 56
        var started = false
        while shift >= 0 {
            var byte_value = (value >> shift) & 255
            if started {
                this.sllImm(rd, rd, 8)
                this.oriImm(rd, rd, byte_value)
            } else if byte_value != 0 || shift == 0 {
                this.addiImm(rd, RV_ZERO, byte_value)
                started = true
            }
            shift -= 8
        }
    }
}
