// ============================================================================
// compiler / backend —— RISC-V（RV32/RV64）手写汇编器
//
// 与 asm_arm.y 同一套骨架：输入 .s，输出 ELF64 可重定位目标文件（EM_RISCV）。
// 代码镜像复用 RiscvCodeGenerator：.text 写 emitter，.rodata 写 dataEmitter，
// 符号表与 .rela.text 由 RiscvElfWriter 落盘。
//
// 覆盖范围（RV32I/RV64I + M + A + 常用伪指令）：
//   * 整数运算：add sub sll slt sltu xor srl sra or and（RV64 另有 addw subw
//     sllw srlw sraw）；
//   * M 扩展：mul mulh mulhsu mulhu div divu rem remu（RV64 另有 *w 形式）；
//   * 立即数：addi slti sltiu xori ori andi slli srli srai（RV64 另有 *iw）；
//   * 访存：lb lh lw ld lbu lhu lwu / sb sh sw sd；
//   * 分支：beq bne blt bge bltu bgeu；跳转：jal jalr；
//   * 高位立即数：lui auipc；
//   * 系统：ecall ebreak fence fence.i、csrrw csrrs csrrc csrrwi csrrsi csrrci；
//   * A 扩展：lr.w/sc.w 与 9 条 amo*.w（RV64 另有 .d 形式）；
//   * 伪指令：nop li la mv not neg negw seqz snez sltz sgtz beqz bnez blez bgez
//     bltz bgtz j jr ret call tail。
//
// 调用/取地址的重定位与代码生成器保持一致：
//   call/tail → auipc ra + jalr（R_RISCV_CALL），la → auipc+addi（HI20/LO12_I）。
// ============================================================================

/* 一条待回填的本地分支/跳转 */
import "backend/arm" { a32_strip_comment }
import "backend/x86" { asm_find_colon, asm_is_number, asm_number, asm_split_operands, asm_trim, asm_word_end }
import "semantic" { SemanticContext }

export class RvAsmSite {
    var position: int = 0
    var name: string = ""
    /* 0 = B 型条件分支，1 = JAL */
    var kind: int = 0

    init(position: int, name: string, kind: int) {
        this.position = position
        this.name = name
        this.kind = kind
    }
}

/* RISC-V 寄存器名 → 编号；未知返回 -1 */
export function rv_register(text: string): int {
    var name = asm_trim(text)
    if name.length == 0 {
        return -1
    }
    if name == "zero" {
        return 0
    }
    if name == "ra" {
        return 1
    }
    if name == "sp" {
        return 2
    }
    if name == "gp" {
        return 3
    }
    if name == "tp" {
        return 4
    }
    if name == "fp" || name == "s0" {
        return 8
    }
    if name == "a0" {
        return 10
    }
    if name == "a1" {
        return 11
    }
    if name == "a2" {
        return 12
    }
    if name == "a3" {
        return 13
    }
    if name == "a4" {
        return 14
    }
    if name == "a5" {
        return 15
    }
    if name == "a6" {
        return 16
    }
    if name == "a7" {
        return 17
    }
    if name.length >= 2 && (name.charCodeAt(0) == 't' || name.charCodeAt(0) == 's' ||
                            name.charCodeAt(0) == 'x') {
        var digits = name.substring(1, name.length - 1)
        if digits.length > 0 && asm_is_number(digits ) {
            var number = asm_number(digits)
            var prefix = name.substring(0, 1)
            if prefix == "x" {
                if number >= 0 && number <= 31 {
                    return number
                }
                return -1
            }
            if prefix == "t" {
                if number >= 0 && number <= 2 {
                    return 5 + number
                }
                if number >= 3 && number <= 6 {
                    return 28 + (number - 3)
                }
                return -1
            }
            if prefix == "s" {
                if number == 0 || number == 1 {
                    return 8 + number
                }
                if number >= 2 && number <= 11 {
                    return 16 + number
                }
                return -1
            }
        }
    }
    return -1
}

/* 操作数里的整数（可带 '#'），失败返回 false */
export function rv_try_immediate(text: string, out_value: Vector<int>): bool {
    var token = asm_trim(text)
    if token.length == 0 {
        return false
    }
    if token.charCodeAt(0) == '#' {
        token = asm_trim(token.substring(1, token.length - 1))
    }
    if !asm_is_number(token ) {
        return false
    }
    out_value.push(asm_number(token))
    return true
}

export class RiscvAsmAssembler {
    var context: SemanticContext
    var sourcePath: string
    var text: string
    var image: RiscvCodeGenerator
    var errors: int = 0
    var currentSection: int = 0
    var symbolSections: Map<string, int> = new Map<string, int>()
    var sites: Vector<RvAsmSite>
    var pcrelCounter: int = 0
    /* 上一次 parseMemoryOperand 的结果（避免多返回值） */
    var pendingOffset: int = 0
    var pendingBase: int = 0

    init(context: SemanticContext, source_path: string, text: string,
         image: RiscvCodeGenerator) {
        this.context = context
        this.sourcePath = source_path
        this.text = text
        this.image = image
        this.errors = 0
        this.currentSection = 0
        this.symbolSections = new Map<string, int>()
        this.sites = []
        this.pcrelCounter = 0
    }

    assemble(): bool {
        var lines = this.text.split("\n")
        this.text = ""
        var line_index = 0
        while line_index < lines.length {
            var raw = lines[line_index]
            line_index += 1
            var line = asm_trim(a32_strip_comment(raw))
            if line.length == 0 {
                continue
            }
            var colon = asm_find_colon(line)
            if colon > 0 {
                var label_name = asm_trim(line.substring(0, colon))
                var rest = asm_trim(line.substring(colon + 1, line.length - colon - 1))
                this.defineLabel(label_name, line_index)
                line = rest
                if line.length == 0 {
                    continue
                }
            }
            if line.charCodeAt(0) == '.' {
                this.directive(line, line_index)
            } else {
                this.instruction(line, line_index)
            }
        }
        this.resolveSites()
        lines.releaseAll()
        this.symbolSections.releaseAll()
        return this.errors == 0
    }

    /* ------------------------------------------------------------ 基础 */

    fail(message: string, line_number: int) {
        this.errors += 1
        this.context.bag.error(this.sourcePath, line_number, 0, "A0001", message)
    }

    position(): int {
        return this.image.emitter.position()
    }

    emitWord(value: int) {
        this.image.emitter.emitInt32(value & 0xFFFFFFFF)
    }

    defineLabel(name: string, line_number: int) {
        if name.length == 0 {
            this.fail("汇编：空标签", line_number)
            return
        }
        if this.symbolSections.has(name ) {
            this.fail("汇编：符号重复定义 '" + name + "'", line_number)
            return
        }
        if this.currentSection == 0 {
            var offset = this.position()
            this.image.emitter.bindLabel(name)
            if name.length < 2 || name.substring(0, 2) != ".L" {
                this.image.functionOffsets.set(name, offset)
            }
        } else {
            this.image.dataEmitter.bindLabel(name)
        }
        this.symbolSections.set(name, this.currentSection)
    }

    /* 本地分支回填：B 型与 J 型的位移都以字节为单位、相对本条指令 */
    resolveSites() {
        for site in this.sites {
            var target = this.image.emitter.labelOffset(site.name)
            if target < 0 {
                this.fail("汇编：未定义的分支标签 '" + site.name + "'", 0)
                continue
            }
            var delta = target - site.position
            var word = this.image.emitter.buffer.getUint32(site.position)
            if site.kind == 0 {
                word = this.insertB(word, delta)
            } else {
                word = this.insertJ(word, delta)
            }
            this.image.emitter.patchInt32(site.position, word)
        }
    }

    insertB(base: int, imm: int): int {
        var bit12 = (imm >> 12) & 1
        var bit11 = (imm >> 11) & 1
        var bits10_5 = (imm >> 5) & 63
        var bits4_1 = (imm >> 1) & 15
        return (base & 0x01FFF07F) | (bit12 << 31) | (bits10_5 << 25) | (bits4_1 << 8) |
               (bit11 << 7)
    }

    insertJ(base: int, imm: int): int {
        var bit20 = (imm >> 20) & 1
        var bit11 = (imm >> 11) & 1
        var bits10_1 = (imm >> 1) & 1023
        var bits19_12 = (imm >> 12) & 255
        return (base & 0xFFF) | (bit20 << 31) | (bits10_1 << 21) | (bit11 << 20) |
               (bits19_12 << 12)
    }

    /* ------------------------------------------------------------ 段与数据 */

    directive(line: string, line_number: int) {
        var end = asm_word_end(line)
        var name = line
        var rest = ""
        if end >= 0 {
            name = line.substring(0, end)
            rest = asm_trim(line.substring(end + 1, line.length - end - 1))
        }
        if name == ".text" {
            this.currentSection = 0
            return
        }
        if name == ".data" || name == ".rodata" || name == ".section" {
            this.currentSection = 1
            return
        }
        if name == ".globl" || name == ".global" || name == ".extern" ||
           name == ".type" || name == ".size" || name == ".option" ||
           name == ".attribute" || name == ".align" || name == ".p2align" ||
           name == ".balign" {
            return
        }
        if name == ".byte" {
            this.emitDataValues(rest, 1, line_number)
            return
        }
        if name == ".short" || name == ".hword" || name == ".half" || name == ".2byte" {
            this.emitDataValues(rest, 2, line_number)
            return
        }
        if name == ".word" || name == ".long" || name == ".4byte" || name == ".int" {
            this.emitDataValues(rest, 4, line_number)
            return
        }
        if name == ".dword" || name == ".quad" || name == ".8byte" {
            this.emitDataValues(rest, 8, line_number)
            return
        }
        if name == ".ascii" {
            this.emitString(rest, false, line_number)
            return
        }
        if name == ".asciz" || name == ".string" {
            this.emitString(rest, true, line_number)
            return
        }
        if name == ".zero" || name == ".space" || name == ".skip" {
            var count = 0
            if asm_is_number(asm_trim(rest)) {
                count = asm_number(asm_trim(rest))
            }
            var index = 0
            while index < count {
                this.image.dataEmitter.emitByte(0)
                index += 1
            }
            return
        }
        this.fail("汇编：未知伪指令 '" + name + "'", line_number)
    }

    emitDataValues(rest: string, width: int, line_number: int) {
        var parts = asm_split_operands(rest)
        for part in parts {
            var token = asm_trim(part)
            if token.length == 0 {
                continue
            }
            if !asm_is_number(token ) {
                this.fail("汇编：数据伪指令暂只支持常数 '" + token + "'", line_number)
                continue
            }
            var value = asm_number(token)
            var byte_index = 0
            while byte_index < width {
                this.image.dataEmitter.emitByte((value >> (8 * byte_index)) & 255)
                byte_index += 1
            }
        }
    }

    emitString(rest: string, zero_terminated: bool, line_number: int) {
        var token = asm_trim(rest)
        if token.length < 2 || token.charCodeAt(0) != '"' {
            this.fail("汇编：字符串常量格式错误", line_number)
            return
        }
        var index = 1
        while index < token.length {
            var code = token.charCodeAt(index)
            if code == '"' {
                break
            }
            if code == '\\' && index + 1 < token.length {
                var next = token.charCodeAt(index + 1)
                if next == 'n' {
                    this.image.dataEmitter.emitByte(10)
                } else if next == 't' {
                    this.image.dataEmitter.emitByte(9)
                } else if next == 'r' {
                    this.image.dataEmitter.emitByte(13)
                } else if next == '0' {
                    this.image.dataEmitter.emitByte(0)
                } else {
                    this.image.dataEmitter.emitByte(next)
                }
                index += 2
                continue
            }
            this.image.dataEmitter.emitByte(code)
            index += 1
        }
        if zero_terminated {
            this.image.dataEmitter.emitByte(0)
        }
    }

    /* ------------------------------------------------------------ 编码工具 */

    encodeR(funct7: int, rs2: int, rs1: int, funct3: int, rd: int): int {
        return (funct7 << 25) | ((rs2 & 31) << 20) | ((rs1 & 31) << 15) |
               ((funct3 & 7) << 12) | ((rd & 31) << 7) | 0x33
    }

    encodeROp(funct7: int, rs2: int, rs1: int, funct3: int, rd: int, opcode: int): int {
        return (funct7 << 25) | ((rs2 & 31) << 20) | ((rs1 & 31) << 15) |
               ((funct3 & 7) << 12) | ((rd & 31) << 7) | (opcode & 0x7F)
    }

    encodeI(imm: int, rs1: int, funct3: int, rd: int, opcode: int): int {
        return ((imm & 4095) << 20) | ((rs1 & 31) << 15) | ((funct3 & 7) << 12) |
               ((rd & 31) << 7) | opcode
    }

    encodeS(imm: int, rs2: int, rs1: int, funct3: int): int {
        var low = imm & 31
        var high = (imm >> 5) & 127
        return (high << 25) | ((rs2 & 31) << 20) | ((rs1 & 31) << 15) |
               ((funct3 & 7) << 12) | (low << 7) | 0x23
    }

    encodeU(imm20: int, rd: int, opcode: int): int {
        return ((imm20 & 0xFFFFF) << 12) | ((rd & 31) << 7) | opcode
    }

    /* ------------------------------------------------------------ 指令 */

    instruction(line: string, line_number: int) {
        if this.currentSection != 0 {
            this.fail("汇编：指令只能出现在 .text 段", line_number)
            return
        }
        var end = asm_word_end(line)
        var mnemonic = line
        var rest = ""
        if end >= 0 {
            mnemonic = line.substring(0, end)
            rest = asm_trim(line.substring(end + 1, line.length - end - 1))
        }
        var operands = asm_split_operands(rest)
        if this.emitPseudo(mnemonic, operands, line_number ) {
            return
        }
        if this.emitInteger(mnemonic, operands, line_number ) {
            return
        }
        if this.emitMemory(mnemonic, operands, line_number ) {
            return
        }
        if this.emitControl(mnemonic, operands, line_number ) {
            return
        }
        if this.emitSystem(mnemonic, operands, line_number ) {
            return
        }
        this.fail("汇编：未知或暂未实现的 RISC-V 指令 '" + mnemonic + "'", line_number)
    }

    /* ------------------------------------------------------------ 伪指令 */

    emitPseudo(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if mnemonic == "nop" {
            this.emitWord(this.encodeI(0, 0, 0, 0, 0x13))
            return true
        }
        if mnemonic == "ret" {
            this.emitWord(this.encodeI(0, 1, 0, 0, 0x67))
            return true
        }
        if mnemonic == "mv" {
            return false
        }
        if mnemonic == "mv" {
            if operands.length < 2 {
                this.fail("汇编：mv 需要 2 个操作数", line_number)
                return true
            }
            var rd = rv_register(operands[0])
            var rs = rv_register(operands[1])
            if rd < 0 || rs < 0 {
                this.fail("汇编：mv 的操作数必须是寄存器", line_number)
                return true
            }
            this.emitWord(this.encodeI(0, rs, 0, rd, 0x13))
            return true
        }
        if mnemonic == "li" {
            if operands.length < 2 {
                this.fail("汇编：li 需要 2 个操作数", line_number)
                return true
            }
            var rd_li = rv_register(operands[0])
            if rd_li < 0 {
                this.fail("汇编：li 的目标必须是寄存器", line_number)
                return true
            }
            var vector: Vector<int> = []
            if !rv_try_immediate(operands[1], vector ) {
                this.fail("汇编：li 需要立即数", line_number)
                return true
            }
            this.emitLoadConstant(rd_li, vector[0])
            return true
        }
        if mnemonic == "la" {
            if operands.length < 2 {
                this.fail("汇编：la 需要 2 个操作数", line_number)
                return true
            }
            var rd_la = rv_register(operands[0])
            if rd_la < 0 {
                this.fail("汇编：la 的目标必须是寄存器", line_number)
                return true
            }
            this.emitAddressOf(asm_trim(operands[1]), rd_la)
            return true
        }
        if mnemonic == "not" {
            return this.emitTwoRegImm(operands, -1, 0, 4, line_number)
        }
        if mnemonic == "neg" || mnemonic == "negw" || mnemonic == "sext.w" {
            return false
        }
        if mnemonic == "neg" {
            if operands.length < 2 {
                this.fail("汇编：neg 需要 2 个操作数", line_number)
                return true
            }
            var rd_neg = rv_register(operands[0])
            var rs_neg = rv_register(operands[1])
            if rd_neg < 0 || rs_neg < 0 {
                this.fail("汇编：neg 的操作数必须是寄存器", line_number)
                return true
            }
            this.emitWord(this.encodeR(0x20, rs_neg, 0, 0, rd_neg))
            return true
        }
        if mnemonic == "seqz" || mnemonic == "snez" || mnemonic == "sltz" || mnemonic == "sgtz" {
            if operands.length < 2 {
                this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
                return true
            }
            var rd_cmp = rv_register(operands[0])
            var rs_cmp = rv_register(operands[1])
            if rd_cmp < 0 || rs_cmp < 0 {
                this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
                return true
            }
            if mnemonic == "seqz" {
                this.emitWord(this.encodeI(1, rs_cmp, 3, rd_cmp, 0x13))
            } else if mnemonic == "snez" {
                this.emitWord(this.encodeR(0, rs_cmp, 0, 3, rd_cmp))
            } else if mnemonic == "sltz" {
                this.emitWord(this.encodeR(0, rs_cmp, 0, 2, rd_cmp))
            } else {
                this.emitWord(this.encodeR(0, 0, rs_cmp, 2, rd_cmp))
            }
            return true
        }
        if mnemonic == "j" || mnemonic == "call" || mnemonic == "tail" {
            if operands.length < 1 {
                this.fail("汇编：" + mnemonic + " 缺少目标", line_number)
                return true
            }
            var target = asm_trim(operands[0])
            if mnemonic == "j" {
                var at_j = this.position()
                this.emitWord(0x0000006F)
                this.sites.push(new RvAsmSite(at_j, target, 1))
                return true
            }
            this.emitCallRelocation(target, mnemonic == "tail")
            return true
        }
        if mnemonic == "jr" {
            if operands.length < 1 {
                this.fail("汇编：jr 需要寄存器操作数", line_number)
                return true
            }
            var rs_jr = rv_register(operands[0])
            if rs_jr < 0 {
                this.fail("汇编：jr 的操作数必须是寄存器", line_number)
                return true
            }
            this.emitWord(this.encodeI(0, rs_jr, 0, 0, 0x67))
            return true
        }
        if mnemonic == "beqz" || mnemonic == "bnez" || mnemonic == "blez" ||
           mnemonic == "bgez" || mnemonic == "bltz" || mnemonic == "bgtz" {
            if operands.length < 2 {
                this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
                return true
            }
            var rs_b = rv_register(operands[0])
            if rs_b < 0 {
                this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
                return true
            }
            var funct3 = 0
            var swap = 0
            if mnemonic == "beqz" {
                funct3 = 0
            } else if mnemonic == "bnez" {
                funct3 = 1
            } else if mnemonic == "bltz" {
                funct3 = 4
            } else if mnemonic == "bgez" {
                funct3 = 5
            } else if mnemonic == "blez" {
                funct3 = 5
                swap = 1
            } else {
                funct3 = 4
                swap = 1
            }
            var at_b = this.position()
            var base_word = (funct3 << 12) | 0x63
            if swap == 0 {
                base_word = base_word | ((rs_b & 31) << 15)
            } else {
                base_word = base_word | ((rs_b & 31) << 20)
            }
            this.emitWord(base_word)
            this.sites.push(new RvAsmSite(at_b, asm_trim(operands[1]), 0))
            return true
        }
        if mnemonic == "ble" || mnemonic == "bgt" || mnemonic == "bleu" || mnemonic == "bgtu" {
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            var rs1_p = rv_register(operands[0])
            var rs2_p = rv_register(operands[1])
            if rs1_p < 0 || rs2_p < 0 {
                this.fail("汇编：" + mnemonic + " 前两个操作数必须是寄存器", line_number)
                return true
            }
            var funct3_p = 5
            if mnemonic == "bgt" {
                funct3_p = 4
            } else if mnemonic == "bleu" {
                funct3_p = 7
            } else if mnemonic == "bgtu" {
                funct3_p = 6
            }
            var at_p = this.position()
            this.emitWord((rs2_p << 20) | (rs1_p << 15) | (funct3_p << 12) | 0x63)
            this.sites.push(new RvAsmSite(at_p, asm_trim(operands[2]), 0))
            return true
        }
        return false
    }

    /* 单寄存器 + 立即数形式的伪指令（not = xori rd, rs, -1） */
    emitTwoRegImm(operands: Vector<string>, imm: int, funct3: int, rd_unused: int,
                  line_number: int): bool {
        if operands.length < 2 {
            this.fail("汇编：该指令需要 2 个操作数", line_number)
            return true
        }
        var rd = rv_register(operands[0])
        var rs = rv_register(operands[1])
        if rd < 0 || rs < 0 {
            this.fail("汇编：操作数必须是寄存器", line_number)
            return true
        }
        this.emitWord(this.encodeI(imm, rs, funct3, rd, 0x13))
        return true
    }

    /* li：12 位立即数一条 addi，32 位有符号 lui+addiw，其余逐字节拼 */
    emitLoadConstant(rd: int, value: int) {
        if value >= -2048 && value <= 2047 {
            this.emitWord(this.encodeI(value, 0, 0, rd, 0x13))
            return
        }
        if value >= -2147483648 && value <= 2147483647 {
            var high = (value + 0x800) >> 12
            var low = value - (high << 12)
            this.emitWord(this.encodeU(high & 0xFFFFF, rd, 0x37))
            this.emitWord(this.encodeI(low, rd, 0, rd, 0x1B))
            return
        }
        var shift = 56
        var started = false
        while shift >= 0 {
            var byte_value = (value >> shift) & 255
            if started {
                this.emitWord(this.encodeI(8, rd, 1, rd, 0x13))
                this.emitWord(this.encodeI(byte_value, rd, 6, rd, 0x13))
            } else if byte_value != 0 || shift == 0 {
                this.emitWord(this.encodeI(byte_value, 0, 0, rd, 0x13))
                started = true
            }
            shift -= 8
        }
    }

    /* call/tail：auipc ra + jalr ra（R_RISCV_CALL 覆盖两条指令） */
    emitCallRelocation(symbol: string, tail: bool) {
        var position = this.position()
        this.emitWord(this.encodeU(0, 1, 0x17))
        this.emitWord(this.encodeI(0, 1, 0, 1, 0x67))
        this.image.relocations.push(new RiscvRelocation(position, RV_RELOC_CALL, symbol, 0))
    }

    /* la：auipc + addi（%pcrel_hi + %pcrel_lo） */
    emitAddressOf(symbol: string, rd: int) {
        var high_position = this.position()
        this.emitWord(this.encodeU(0, rd, 0x17))
        this.image.relocations.push(new RiscvRelocation(high_position, RV_RELOC_PCREL_HI20,
                                                        symbol, 0))
        this.pcrelCounter += 1
        var aux_label = ".Lpcrel_" + (string)this.pcrelCounter
        this.image.localSymbols.set(aux_label, high_position)
        this.image.localSymbolOrder.push(aux_label)
        var low_position = this.position()
        this.emitWord(this.encodeI(0, rd, 0, rd, 0x13))
        this.image.relocations.push(new RiscvRelocation(low_position, RV_RELOC_PCREL_LO12_I,
                                                        aux_label, 0))
    }

    /* ------------------------------------------------------------ 整数运算 */

    emitInteger(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        /* R 型三寄存器 */
        var funct7 = -1
        var funct3 = 0
        var is_word = false
        if mnemonic == "add" {
            funct7 = 0
            funct3 = 0
        } else if mnemonic == "sub" {
            funct7 = 0x20
            funct3 = 0
        } else if mnemonic == "sll" {
            funct7 = 0
            funct3 = 1
        } else if mnemonic == "slt" {
            funct7 = 0
            funct3 = 2
        } else if mnemonic == "sltu" {
            funct7 = 0
            funct3 = 3
        } else if mnemonic == "xor" {
            funct7 = 0
            funct3 = 4
        } else if mnemonic == "srl" {
            funct7 = 0
            funct3 = 5
        } else if mnemonic == "sra" {
            funct7 = 0x20
            funct3 = 5
        } else if mnemonic == "or" {
            funct7 = 0
            funct3 = 6
        } else if mnemonic == "and" {
            funct7 = 0
            funct3 = 7
        } else if mnemonic == "mul" {
            funct7 = 1
            funct3 = 0
        } else if mnemonic == "mulh" {
            funct7 = 1
            funct3 = 1
        } else if mnemonic == "mulhsu" {
            funct7 = 1
            funct3 = 2
        } else if mnemonic == "mulhu" {
            funct7 = 1
            funct3 = 3
        } else if mnemonic == "div" {
            funct7 = 1
            funct3 = 4
        } else if mnemonic == "divu" {
            funct7 = 1
            funct3 = 5
        } else if mnemonic == "rem" {
            funct7 = 1
            funct3 = 6
        } else if mnemonic == "remu" {
            funct7 = 1
            funct3 = 7
        } else if mnemonic == "addw" {
            funct7 = 0
            funct3 = 0
            is_word = true
        } else if mnemonic == "subw" {
            funct7 = 0x20
            funct3 = 0
            is_word = true
        } else if mnemonic == "sllw" {
            funct7 = 0
            funct3 = 1
            is_word = true
        } else if mnemonic == "srlw" {
            funct7 = 0
            funct3 = 5
            is_word = true
        } else if mnemonic == "sraw" {
            funct7 = 0x20
            funct3 = 5
            is_word = true
        } else if mnemonic == "mulw" {
            funct7 = 1
            funct3 = 0
            is_word = true
        } else if mnemonic == "divw" {
            funct7 = 1
            funct3 = 4
            is_word = true
        } else if mnemonic == "divuw" {
            funct7 = 1
            funct3 = 5
            is_word = true
        } else if mnemonic == "remw" {
            funct7 = 1
            funct3 = 6
            is_word = true
        } else if mnemonic == "remuw" {
            funct7 = 1
            funct3 = 7
            is_word = true
        }
        if funct7 >= 0 {
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            var rd = rv_register(operands[0])
            var rs1 = rv_register(operands[1])
            var rs2 = rv_register(operands[2])
            if rd < 0 || rs1 < 0 || rs2 < 0 {
                this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
                return true
            }
            var opcode_r = 0x33
            if is_word {
                opcode_r = 0x3B
            }
            this.emitWord(this.encodeROp(funct7, rs2, rs1, funct3, rd, opcode_r))
            return true
        }
        /* I 型立即数 */
        var imm_funct3 = -1
        var shift_kind = 0
        if mnemonic == "addi" {
            imm_funct3 = 0
        } else if mnemonic == "slti" {
            imm_funct3 = 2
        } else if mnemonic == "sltiu" {
            imm_funct3 = 3
        } else if mnemonic == "xori" {
            imm_funct3 = 4
        } else if mnemonic == "ori" {
            imm_funct3 = 6
        } else if mnemonic == "andi" {
            imm_funct3 = 7
        } else if mnemonic == "slli" {
            imm_funct3 = 1
            shift_kind = 1
        } else if mnemonic == "srli" {
            imm_funct3 = 5
            shift_kind = 2
        } else if mnemonic == "srai" {
            imm_funct3 = 5
            shift_kind = 3
        } else if mnemonic == "addiw" {
            imm_funct3 = 0
            shift_kind = 4
        } else if mnemonic == "slliw" {
            imm_funct3 = 1
            shift_kind = 5
        } else if mnemonic == "srliw" {
            imm_funct3 = 5
            shift_kind = 6
        } else if mnemonic == "sraiw" {
            imm_funct3 = 5
            shift_kind = 7
        } else if mnemonic == "lui" || mnemonic == "auipc" {
            if operands.length < 2 {
                this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
                return true
            }
            var rd_u = rv_register(operands[0])
            var vector_u: Vector<int> = []
            if rd_u < 0 || !rv_try_immediate(operands[1], vector_u) {
                this.fail("汇编：" + mnemonic + " 的操作数格式错误", line_number)
                return true
            }
            var op_u = 0x37
            if mnemonic == "auipc" {
                op_u = 0x17
            }
            this.emitWord(this.encodeU(vector_u[0], rd_u, op_u))
            return true
        }
        if imm_funct3 >= 0 {
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            var rd_i = rv_register(operands[0])
            var rs1_i = rv_register(operands[1])
            var vector: Vector<int> = []
            if rd_i < 0 || rs1_i < 0 || !rv_try_immediate(operands[2], vector) {
                this.fail("汇编：" + mnemonic + " 的操作数格式错误", line_number)
                return true
            }
            var imm = vector[0]
            var opcode_i = 0x13
            if shift_kind == 4 || shift_kind == 5 || shift_kind == 6 || shift_kind == 7 {
                opcode_i = 0x1B
            }
            if shift_kind == 3 {
                imm = imm | 0x400
            } else if shift_kind == 5 {
                imm = imm & 0x1F
            } else if shift_kind == 6 {
                imm = imm & 0x1F
            } else if shift_kind == 7 {
                imm = (imm & 0x1F) | 0x400
            }
            this.emitWord(this.encodeI(imm, rs1_i, imm_funct3, rd_i, opcode_i))
            return true
        }
        return false
    }

    /* ------------------------------------------------------------ 访存 */

    emitMemory(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var load_funct3 = -1
        var opcode = 0x03
        if mnemonic == "lb" {
            load_funct3 = 0
        } else if mnemonic == "lh" {
            load_funct3 = 1
        } else if mnemonic == "lw" {
            load_funct3 = 2
        } else if mnemonic == "ld" {
            load_funct3 = 3
        } else if mnemonic == "lbu" {
            load_funct3 = 4
        } else if mnemonic == "lhu" {
            load_funct3 = 5
        } else if mnemonic == "lwu" {
            load_funct3 = 6
        }
        if load_funct3 >= 0 {
            if operands.length < 2 {
                this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
                return true
            }
            var rd = rv_register(operands[0])
            if rd < 0 {
                this.fail("汇编：" + mnemonic + " 的目标必须是寄存器", line_number)
                return true
            }
            var parsed = this.parseMemoryOperand(asm_trim(operands[1]))
            if !parsed {
                this.fail("汇编：无法解析地址 '" + operands[1] + "'", line_number)
                return true
            }
            this.emitWord(this.encodeI(this.pendingOffset, this.pendingBase, load_funct3, rd,
                                       opcode))
            return true
        }
        var store_funct3 = -1
        if mnemonic == "sb" {
            store_funct3 = 0
        } else if mnemonic == "sh" {
            store_funct3 = 1
        } else if mnemonic == "sw" {
            store_funct3 = 2
        } else if mnemonic == "sd" {
            store_funct3 = 3
        }
        if store_funct3 >= 0 {
            if operands.length < 2 {
                this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
                return true
            }
            var rs2 = rv_register(operands[0])
            if rs2 < 0 {
                this.fail("汇编：" + mnemonic + " 的源必须是寄存器", line_number)
                return true
            }
            var parsed_store = this.parseMemoryOperand(asm_trim(operands[1]))
            if !parsed_store {
                this.fail("汇编：无法解析地址 '" + operands[1] + "'", line_number)
                return true
            }
            this.emitWord(this.encodeS(this.pendingOffset, rs2, this.pendingBase,
                                       store_funct3))
            return true
        }
        return false
    }

    /* 解析 "offset(rs1)" / "(rs1)" / "rs1" */
    parseMemoryOperand(text: string): bool {
        var open = text.indexOf("(")
        if open < 0 {
            return false
        }
        var close = text.indexOf(")")
        if close < 0 || close < open {
            return false
        }
        var offset_text = asm_trim(text.substring(0, open))
        var base_text = asm_trim(text.substring(open + 1, close - open - 1))
        var base_register = rv_register(base_text)
        if base_register < 0 {
            return false
        }
        var offset = 0
        if offset_text.length > 0 {
            if !asm_is_number(offset_text ) {
                return false
            }
            offset = asm_number(offset_text)
        }
        this.pendingOffset = offset
        this.pendingBase = base_register
        return true
    }

    /* ------------------------------------------------------------ 控制流 */

    emitControl(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var funct3 = -1
        if mnemonic == "beq" {
            funct3 = 0
        } else if mnemonic == "bne" {
            funct3 = 1
        } else if mnemonic == "blt" {
            funct3 = 4
        } else if mnemonic == "bge" {
            funct3 = 5
        } else if mnemonic == "bltu" {
            funct3 = 6
        } else if mnemonic == "bgeu" {
            funct3 = 7
        }
        if funct3 >= 0 {
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            var rs1 = rv_register(operands[0])
            var rs2 = rv_register(operands[1])
            if rs1 < 0 || rs2 < 0 {
                this.fail("汇编：" + mnemonic + " 前两个操作数必须是寄存器", line_number)
                return true
            }
            var at = this.position()
            this.emitWord((rs2 << 20) | (rs1 << 15) | (funct3 << 12) | 0x63)
            this.sites.push(new RvAsmSite(at, asm_trim(operands[2]), 0))
            return true
        }
        if mnemonic == "jal" {
            if operands.length < 1 {
                this.fail("汇编：jal 缺少目标", line_number)
                return true
            }
            var rd_jal = 1
            var target_index = 0
            var possible_register = rv_register(operands[0])
            var target_text = asm_trim(operands[0])
            if operands.length > 1 {
                if possible_register < 0 {
                    this.fail("汇编：jal 的第一个操作数必须是寄存器", line_number)
                    return true
                }
                rd_jal = possible_register
                target_index = 1
                target_text = asm_trim(operands[1])
            }
            var at_jal = this.position()
            this.emitWord((rd_jal & 31) << 7 | 0x6F)
            this.sites.push(new RvAsmSite(at_jal, target_text, 1))
            return true
        }
        if mnemonic == "jalr" {
            if operands.length < 1 {
                this.fail("汇编：jalr 操作数不足", line_number)
                return true
            }
            var rd_jalr = 1
            var rs1_jalr = 0
            var offset_jalr = 0
            if operands.length == 1 {
                rs1_jalr = rv_register(operands[0])
                if rs1_jalr < 0 {
                    this.fail("汇编：jalr 的操作数必须是寄存器", line_number)
                    return true
                }
            } else if operands.length == 2 {
                rd_jalr = rv_register(operands[0])
                var second = asm_trim(operands[1])
                var parsed_jalr = this.parseMemoryOperand(second)
                if parsed_jalr {
                    rs1_jalr = this.pendingBase
                    offset_jalr = this.pendingOffset
                } else {
                    rs1_jalr = rv_register(second)
                }
                if rd_jalr < 0 || rs1_jalr < 0 {
                    this.fail("汇编：jalr 的操作数格式错误", line_number)
                    return true
                }
            } else {
                rd_jalr = rv_register(operands[0])
                rs1_jalr = rv_register(operands[1])
                var vector: Vector<int> = []
                if rd_jalr < 0 || rs1_jalr < 0 || !rv_try_immediate(operands[2], vector) {
                    this.fail("汇编：jalr 的操作数格式错误", line_number)
                    return true
                }
                offset_jalr = vector[0]
            }
            this.emitWord(this.encodeI(offset_jalr, rs1_jalr, 0, rd_jalr, 0x67))
            return true
        }
        return false
    }

    /* ------------------------------------------------------------ 系统与原子 */

    emitSystem(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if mnemonic == "ecall" {
            this.emitWord(0x00000073)
            return true
        }
        if mnemonic == "ebreak" {
            this.emitWord(0x00100073)
            return true
        }
        if mnemonic == "fence" {
            this.emitWord(0x0FF0000F)
            return true
        }
        if mnemonic == "fence.i" {
            this.emitWord(0x0000100F)
            return true
        }
        /* CSR：csrrw/csrrs/csrrc + 立即数变体，以及 csrr/csrw 伪指令 */
        if mnemonic == "csrrw" || mnemonic == "csrrs" || mnemonic == "csrrc" ||
           mnemonic == "csrrwi" || mnemonic == "csrrsi" || mnemonic == "csrrci" ||
           mnemonic == "csrr" || mnemonic == "csrw" {
            return this.emitCsr(mnemonic, operands, line_number)
        }
        /* A 扩展：lr/sc/amo* */
        if mnemonic == "lr.w" || mnemonic == "lr.d" || mnemonic == "sc.w" ||
           mnemonic == "sc.d" || mnemonic == "amoswap.w" || mnemonic == "amoadd.w" ||
           mnemonic == "amoxor.w" || mnemonic == "amoand.w" || mnemonic == "amoor.w" ||
           mnemonic == "amomin.w" || mnemonic == "amomax.w" ||
           mnemonic == "amominu.w" || mnemonic == "amomaxu.w" ||
           mnemonic == "amoswap.d" || mnemonic == "amoadd.d" ||
           mnemonic == "amoxor.d" || mnemonic == "amoand.d" || mnemonic == "amoor.d" ||
           mnemonic == "amomin.d" || mnemonic == "amomax.d" ||
           mnemonic == "amominu.d" || mnemonic == "amomaxu.d" {
            return this.emitAtomic(mnemonic, operands, line_number)
        }
        return false
    }

    /* CSR 指令 */
    emitCsr(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var funct3 = 1
        if mnemonic == "csrrs" || mnemonic == "csrr" {
            funct3 = 2
        } else if mnemonic == "csrrc" {
            funct3 = 3
        } else if mnemonic == "csrrwi" {
            funct3 = 5
        } else if mnemonic == "csrrsi" {
            funct3 = 6
        } else if mnemonic == "csrrci" {
            funct3 = 7
        }
        var rd = 0
        var rs1 = 0
        var csr = 0
        if mnemonic == "csrr" {
            if operands.length < 2 {
                this.fail("汇编：csrr 需要 2 个操作数", line_number)
                return true
            }
            rd = rv_register(operands[0])
            var vector: Vector<int> = []
            if rd < 0 || !rv_try_immediate(operands[1], vector) {
                this.fail("汇编：csrr 的操作数格式错误", line_number)
                return true
            }
            csr = vector[0]
        } else if mnemonic == "csrw" {
            if operands.length < 2 {
                this.fail("汇编：csrw 需要 2 个操作数", line_number)
                return true
            }
            var vector_w: Vector<int> = []
            if !rv_try_immediate(operands[0], vector_w) {
                this.fail("汇编：csrw 的第一操作数必须是 CSR 号", line_number)
                return true
            }
            csr = vector_w[0]
            rs1 = rv_register(operands[1])
            if rs1 < 0 {
                this.fail("汇编：csrw 的第二操作数必须是寄存器", line_number)
                return true
            }
        } else {
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            rd = rv_register(operands[0])
            var vector_src: Vector<int> = []
            if rd < 0 || !rv_try_immediate(operands[1], vector_src) {
                this.fail("汇编：" + mnemonic + " 的操作数格式错误", line_number)
                return true
            }
            csr = vector_src[0]
            if funct3 >= 5 {
                var vector_imm: Vector<int> = []
                if !rv_try_immediate(operands[2], vector_imm) {
                    this.fail("汇编：" + mnemonic + " 的第三操作数必须是立即数", line_number)
                    return true
                }
                rs1 = vector_imm[0] & 31
            } else {
                rs1 = rv_register(operands[2])
                if rs1 < 0 {
                    this.fail("汇编：" + mnemonic + " 的第三操作数必须是寄存器", line_number)
                    return true
                }
            }
        }
        this.emitWord(((csr & 0xFFF) << 20) | ((rs1 & 31) << 15) | (funct3 << 12) |
                      ((rd & 31) << 7) | 0x73)
        return true
    }

    /* A 扩展：lr / sc / amo*（.w 与 .d 两种宽度） */
    emitAtomic(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var funct3 = 2
        if mnemonic.substring(mnemonic.length - 2, 2) == ".d" {
            funct3 = 3
        }
        var base_name = mnemonic.substring(0, mnemonic.length - 2)
        if base_name == "lr" {
            if operands.length < 2 {
                this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
                return true
            }
            var rd_lr = rv_register(operands[0])
            if rd_lr < 0 || !this.parseMemoryOperand(asm_trim(operands[1])) {
                this.fail("汇编：" + mnemonic + " 的操作数格式错误", line_number)
                return true
            }
            this.emitWord((0x02 << 27) | ((this.pendingBase & 31) << 15) | (funct3 << 12) |
                          ((rd_lr & 31) << 7) | 0x2F)
            return true
        }
        if operands.length < 3 {
            this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
            return true
        }
        var rd_amo = rv_register(operands[0])
        var rs2_amo = rv_register(operands[1])
        if rd_amo < 0 || rs2_amo < 0 || !this.parseMemoryOperand(asm_trim(operands[2])) {
            this.fail("汇编：" + mnemonic + " 的操作数格式错误", line_number)
            return true
        }
        var funct5 = 0
        if base_name == "sc" {
            funct5 = 0x03
        } else if base_name == "amoswap" {
            funct5 = 0x01
        } else if base_name == "amoadd" {
            funct5 = 0x00
        } else if base_name == "amoxor" {
            funct5 = 0x04
        } else if base_name == "amoand" {
            funct5 = 0x0C
        } else if base_name == "amoor" {
            funct5 = 0x08
        } else if base_name == "amomin" {
            funct5 = 0x10
        } else if base_name == "amomax" {
            funct5 = 0x14
        } else if base_name == "amominu" {
            funct5 = 0x18
        } else {
            funct5 = 0x1C
        }
        this.emitWord((funct5 << 27) | ((rs2_amo & 31) << 20) |
                      ((this.pendingBase & 31) << 15) | (funct3 << 12) |
                      ((rd_amo & 31) << 7) | 0x2F)
        return true
    }
}
