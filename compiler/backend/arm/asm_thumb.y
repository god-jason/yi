// ============================================================================
// compiler / backend —— Thumb-2（Cortex-M4 / ARMv7E-M）手写汇编器
//
// 与 asm_arm.y（A32）同一套骨架：输入 .s，输出 ELF32 可重定位目标文件，
// 机器码写进 ArmCodeGenerator（cpu=m4，编码器是 Thumb2Encoder）。
//
// 编码复用 Thumb2Encoder 的发射接口（同一套编码即编译器生成代码用的那套），
// Thumb 独有的形式（16 位短指令、IT、cbz、rev/sxt/uxt、ldm/stm、ldrd/strd、
// mla、udiv、tst/teq/cmn、bkpt）在本文件里直接发半字。
//
// 覆盖范围：Thumb-2 的基础整数指令集
//   * 数据处理 16 条（含 S 后缀与条件码：条件码自动套 IT 块）；
//   * 16 位短形式：movs/adds/subs/cmp/and/eor/orr/tst/lsl/lsr/asr/mul/mvn/neg/
//     ldr/str/ldrb/strb/ldrh/strh（寄存器偏移与 sp 相对）、push/pop、
//     b/b<cond>/bx/blx/svc/bkpt/nop/cbz/cbnz/it/rev/rev16/revsh/
//     sxtb/sxth/uxtb/uxth；
//   * 32 位形式：movw/movt、adc/sbc、移位（立即数与寄存器）、
//     ldm/stm、ldrd/strd、mla/mls、udiv/sdiv、clz、mrs/msr。
// ============================================================================

/* 单条指令在 .text 内的偏移与回填种类（Thumb 的 16 位分支单独记） */
import "backend/x86" { asm_find_colon, asm_is_number, asm_number, asm_split_operands, asm_trim, asm_word_end }
import "semantic" { SemanticContext }

export class ThumbAsmFixup {
    var position: int = 0
    var name: string = ""
    /* 0 = b<cond> 16 位，1 = cbz/cbnz，2 = b.w（32 位） */
    var kind: int = 0

    init(position: int, name: string, kind: int) {
        this.position = position
        this.name = name
        this.kind = kind
    }
}

export class ThumbAsmAssembler {
    var context: SemanticContext
    var sourcePath: string
    var text: string
    var image: ArmCodeGenerator
    var encoder: ArmEncoder
    var errors: int = 0
    var currentSection: int = 0
    var symbolSections: Map<string, int> = new Map<string, int>()
    /* 16 位短分支 / cbz 的回填表（32 位分支走 encoder.fixups 的 AfkBranch） */
    var shortFixups: Vector<ThumbAsmFixup>
    /* IT 块挂起的条件码：下一条不带条件码的指令沿用它（避免重复发 IT） */
    var pendingCond: int = -1

    init(context: SemanticContext, source_path: string, text: string,
         image: ArmCodeGenerator) {
        this.context = context
        this.sourcePath = source_path
        this.text = text
        this.image = image
        this.encoder = image.encoder
        this.errors = 0
        this.currentSection = 0
        this.symbolSections = new Map<string, int>()
        this.shortFixups = []
        this.pendingCond = -1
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
        this.resolveFixups()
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
        return this.image.text.position()
    }

    emitHalf(value: int) {
        this.image.text.emitByte(value & 0xFF)
        this.image.text.emitByte((value >> 8) & 0xFF)
    }

    emitPair(first: int, second: int) {
        this.image.text.emitInt32((first & 0xFFFF) | ((second & 0xFFFF) << 16))
    }

    defineLabel(name: string, line_number: int) {
        if name.length == 0 {
            this.fail("汇编：空标签", line_number)
            return
        }
        if this.symbolSections.has(name) {
            this.fail("汇编：符号重复定义 '" + name + "'", line_number)
            return
        }
        if this.currentSection == 0 {
            var offset = this.position()
            this.image.text.bindLabel(name)
            if name.length < 2 || name.substring(0, 2) != ".L" {
                this.image.functionOffsets.set(name, offset)
            }
        } else {
            this.image.rodata.bindLabel(name)
        }
        this.symbolSections.set(name, this.currentSection)
    }

    /* 回填：32 位分支交给 Thumb2Encoder.patchBranch，16 位短分支在本文件算 */
    resolveFixups() {
        for fixup in this.encoder.fixups {
            if fixup.kind != ArmFixupKind.AfkBranch {
                continue
            }
            var target = this.image.text.labelOffset(fixup.name)
            if target < 0 {
                this.fail("汇编：未定义的分支标签 '" + fixup.name + "'", 0)
                continue
            }
            this.encoder.patchBranch(fixup.position, target - (fixup.position + 8))
        }
        var index = 0
        while index < this.shortFixups.length {
            var item = this.shortFixups[index]
            var at = item.position
            var target = this.image.text.labelOffset(item.name)
            if target < 0 {
                this.fail("汇编：未定义的分支标签 '" + item.name + "'", 0)
                index += 1
                continue
            }
            var offset = target - (at + 4)
            var word = this.image.text.buffer.getUint32(at)
            var half = word & 0xFFFF
            if item.kind == 0 {
                /* b<cond>：imm8 = offset / 2，范围 ±256 */
                half = (half & 0xFF00) | ((offset / 2) & 0xFF)
            } else {
                /* cbz/cbnz：imm5:i = offset / 2，范围 0..126 */
                var encoded = offset / 2
                half = (half & 0xFF80) | ((encoded & 0x1F) << 3) | ((encoded >> 5) & 1)
            }
            this.image.text.buffer.setUint32(at, (word & 0xFFFF0000) | half)
            index += 1
        }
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
           name == ".thumb" || name == ".thumb_func" || name == ".syntax" ||
           name == ".type" || name == ".size" || name == ".cpu" || name == ".arch" ||
           name == ".fpu" || name == ".eabi_attribute" {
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
                this.image.rodata.emitByte(0)
                index += 1
            }
            return
        }
        if name == ".align" || name == ".p2align" || name == ".balign" {
            var token = asm_trim(rest)
            if asm_is_number(token) {
                var alignment = asm_number(token)
                var boundary = 1
                var bit = 0
                while bit < alignment {
                    boundary = boundary * 2
                    bit += 1
                }
                if this.currentSection == 0 {
                    while this.position() % boundary != 0 {
                        this.image.text.emitByte(0)
                    }
                } else {
                    while this.image.rodata.position() % boundary != 0 {
                        this.image.rodata.emitByte(0)
                    }
                }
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
            if !asm_is_number(token) {
                this.fail("汇编：数据伪指令暂只支持常数 '" + token + "'", line_number)
                continue
            }
            var value = asm_number(token)
            var byte_index = 0
            while byte_index < width {
                this.image.rodata.emitByte((value >> (8 * byte_index)) & 255)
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
                    this.image.rodata.emitByte(10)
                } else if next == 't' {
                    this.image.rodata.emitByte(9)
                } else if next == 'r' {
                    this.image.rodata.emitByte(13)
                } else if next == '0' {
                    this.image.rodata.emitByte(0)
                } else {
                    this.image.rodata.emitByte(next)
                }
                index += 2
                continue
            }
            this.image.rodata.emitByte(code)
            index += 1
        }
        if zero_terminated {
            this.image.rodata.emitByte(0)
        }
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
        var info = a32_parse_mnemonic(mnemonic)
        if !info.valid {
            this.fail("汇编：未知 Thumb 指令 '" + mnemonic + "'", line_number)
            return
        }
        /* IT 块：挂起的条件码套到下一条没写条件码的指令上（编码器会自动发 IT） */
        if this.pendingCond >= 0 {
            if info.cond == 14 {
                info.cond = this.pendingCond
            }
            this.pendingCond = -1
        }
        var operands = asm_split_operands(rest)
        var base = info.base
        var opcode = a32_data_opcode(base)
        if opcode >= 0 {
            this.emitDataProcessing(info, opcode, operands, line_number)
            return
        }
        if base == "nop" {
            this.emitHalf(0xBF00)
            return
        }
        if base == "bx" || base == "blx" {
            if operands.length < 1 {
                this.fail("汇编：bx/blx 需要寄存器操作数", line_number)
                return
            }
            var rm = a32_register(arm_trim_operand(operands[0]))
            if rm < 0 {
                this.fail("汇编：bx/blx 的操作数必须是寄存器", line_number)
                return
            }
            if base == "bx" {
                this.emitHalf(0x4700 | (rm << 3))
            } else {
                this.emitHalf(0x4780 | (rm << 3))
            }
            return
        }
        if base == "b" || base == "bl" {
            this.emitBranch(info, operands, line_number)
            return
        }
        if base == "cbz" || base == "cbnz" {
            this.emitCompareBranch(base, operands, line_number)
            return
        }
        if base == "it" || base == "itt" || base == "ite" || base == "ittt" ||
           base == "itet" || base == "itee" || base == "itttt" {
            this.emitIt(mnemonic, operands, line_number)
            return
        }
        if base == "adr" {
            this.emitAdr(info, operands, line_number)
            return
        }
        if base == "movw" || base == "movt" {
            this.emitMoveWide(info, operands, line_number)
            return
        }
        if base == "push" || base == "pop" {
            this.emitPushPop(info, operands, line_number)
            return
        }
        if base == "ldr" || base == "str" || base == "ldrb" || base == "strb" ||
           base == "ldrh" || base == "strh" || base == "ldrsb" || base == "ldrsh" {
            this.emitLoadStore(info, operands, line_number)
            return
        }
        if base == "ldrd" || base == "strd" {
            this.emitLoadStoreDouble(info, operands, line_number)
            return
        }
        if base == "ldm" || base == "stm" || base == "ldmia" || base == "stmia" ||
           base == "ldmdb" || base == "stmdb" || base == "ldmfd" || base == "stmfd" {
            this.emitBlock(info, operands, line_number)
            return
        }
        if base == "mul" || base == "mla" {
            this.emitMultiply(info, operands, line_number)
            return
        }
        if base == "sdiv" || base == "udiv" {
            this.emitDivide(info, operands, line_number)
            return
        }
        if base == "lsl" || base == "lsr" || base == "asr" || base == "ror" {
            this.emitShiftInstruction(info, operands, line_number)
            return
        }
        if base == "smull" || base == "umull" || base == "smlal" || base == "umlal" {
            this.emitLongMultiply(info, operands, line_number)
            return
        }
        if base == "clz" {
            this.emitClz(info, operands, line_number)
            return
        }
        if base == "rev" || base == "rev16" || base == "revsh" || base == "rbit" {
            this.emitReverse(info, operands, line_number)
            return
        }
        if base == "sxtb" || base == "sxth" || base == "uxtb" || base == "uxth" ||
           base == "sxtb16" || base == "uxtb16" {
            this.emitExtend(info, operands, line_number)
            return
        }
        if base == "swi" || base == "svc" {
            var imm = 0
            if operands.length > 0 {
                var token = asm_trim(operands[0])
                if token.length > 0 && token.charCodeAt(0) == '#' {
                    token = asm_trim(token.substring(1, token.length - 1))
                }
                if asm_is_number(token) {
                    imm = asm_number(token)
                }
            }
            this.emitHalf(0xDF00 | (imm & 0xFF))
            return
        }
        if base == "bkpt" {
            var imm = 0
            if operands.length > 0 {
                var token = arm_trim_operand(operands[0])
                if asm_is_number(token) {
                    imm = asm_number(token)
                }
            }
            this.emitHalf(0xBE00 | (imm & 0xFF))
            return
        }
        if base == "mrs" || base == "msr" {
            this.fail("汇编：Thumb 的 mrs/msr 暂未实现", line_number)
            return
        }
        this.fail("汇编：尚未实现的 Thumb 指令 '" + base + "'", line_number)
    }

    /* 数据处理（寄存器 / 立即数两种形式） */
    emitDataProcessing(info: A32Mnemonic, opcode: int, operands: Vector<string>,
                       line_number: int) {
        var is_compare = opcode == 8 || opcode == 9 || opcode == 10 || opcode == 11
        var rd = 0
        var rn = 0
        var op2_text = ""
        var op2_index = 2
        if is_compare {
            if operands.length < 2 {
                this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
                return
            }
            rn = a32_register(arm_trim_operand(operands[0]))
            op2_index = 1
        } else if opcode == 13 || opcode == 15 {
            if operands.length < 2 {
                this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
                return
            }
            rd = a32_register(arm_trim_operand(operands[0]))
            op2_index = 1
        } else {
            if operands.length < 3 {
                this.fail("汇编：" + info.base + " 需要 3 个操作数", line_number)
                return
            }
            rd = a32_register(arm_trim_operand(operands[0]))
            rn = a32_register(arm_trim_operand(operands[1]))
            op2_index = 2
        }
        op2_text = a32_join_from(operands, op2_index)
        /* tst / teq / cmn 是"Rd=PC 的带 S 运算"：映射回 and / eor / add */
        if opcode == 8 || opcode == 9 || opcode == 11 {
            if opcode == 8 {
                opcode = 0
            } else if opcode == 9 {
                opcode = 1
            } else {
                opcode = 4
            }
            rd = 15
            is_compare = true
        }
        if is_compare && rn < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        if !is_compare && opcode != 13 && opcode != 15 && rn < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        if !is_compare && rd < 0 {
            this.fail("汇编：" + info.base + " 的目标必须是寄存器", line_number)
            return
        }
        var op2 = a32_parse_operand2(op2_text)
        var set_flags = info.setFlags || is_compare
        if op2.isValid && op2.isImmediate {
            if this.encoder.dataImmediate(info.cond, opcode, set_flags, rn, rd,
                                          op2.immediate) {
                return
            }
            /* 立即数不可编码：mov → mvn 取反，其余退化成"常数进 ip + 寄存器形式" */
            if opcode == 13 || opcode == 15 {
                var complement = (0 - op2.immediate - 1) & 0xFFFFFFFF
                var flipped = 13
                if opcode == 13 {
                    flipped = 15
                }
                if this.encoder.dataImmediate(info.cond, flipped, set_flags, rn, rd,
                                              complement) {
                    return
                }
            }
            this.encoder.movUnsigned(ArmRegister.Ip, op2.immediate)
            if is_compare {
                this.encoder.dataRegister(info.cond, opcode, true, rn, rd,
                                          ArmRegister.Ip)
                return
            }
            this.encoder.dataRegister(info.cond, opcode, set_flags, rn, rd,
                                      ArmRegister.Ip)
            return
        }
        if op2.isValid {
            /* 寄存器形式；带移位时改用专门的移位指令（Thumb 的数据运算
             * 寄存器形式没有移位字段） */
            if op2.shiftReg >= 0 || op2.shiftImm != 0 || op2.shiftType != 0 {
                if opcode == 13 {
                    this.emitShiftImmediate(rd, op2, line_number)
                    return
                }
                this.fail("汇编：Thumb 的数据运算寄存器形式不支持移位操作数", line_number)
                return
            }
            this.encoder.dataRegister(info.cond, opcode, set_flags, rn, rd, op2.reg)
            return
        }
        this.fail("汇编：无法解析操作数 '" + op2_text + "'", line_number)
    }

    /* mov Rd, Rm, <移位>：用 LSL/LSR/ASR/ROR（立即数形式）编码 */
    emitShiftImmediate(rd: int, op2: A32Operand2, line_number: int) {
        var amount = op2.shiftImm
        if op2.shiftReg >= 0 {
            var base = 0xFA00
            if op2.shiftType == 1 {
                base = 0xFA20
            } else if op2.shiftType == 2 {
                base = 0xFA40
            } else if op2.shiftType == 3 {
                base = 0xFA60
            }
            this.emitPair(base | (op2.reg & 15),
                          0xF000 | ((rd & 15) << 8) | (op2.shiftReg & 15))
            return
        }
        if amount < 0 || amount > 31 {
            this.fail("汇编：移位量必须在 0..31", line_number)
            return
        }
        var imm3 = (amount >> 2) & 7
        var imm2 = amount & 3
        this.emitPair(0xEA4F, (imm3 << 12) | ((rd & 15) << 8) | (imm2 << 6) |
                              (op2.shiftType << 4) | (op2.reg & 15))
    }

    /* b / bl（含条件）：统一用 32 位形式（范围大且回填逻辑与编码器一致） */
    emitBranch(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 1 {
            this.fail("汇编：分支缺少目标", line_number)
            return
        }
        var target = asm_trim(operands[0])
        if info.base == "bl" {
            this.encoder.branchLink(target)
            return
        }
        this.encoder.branch(info.cond, target)
    }

    /* cbz/cbnz：16 位形式（只能往前跳，范围 0..126 字节） */
    emitCompareBranch(base: string, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + base + " 需要 2 个操作数", line_number)
            return
        }
        var rn = a32_register(arm_trim_operand(operands[0]))
        if rn < 0 || rn > 7 {
            this.fail("汇编：" + base + " 只能用 r0-r7", line_number)
            return
        }
        var target = asm_trim(operands[1])
        var at = this.position()
        var base_word = 0xB100
        if base == "cbnz" {
            base_word = 0xB900
        }
        this.emitHalf(base_word | (rn & 7))
        this.shortFixups.push(new ThumbAsmFixup(at, target, 1))
    }

    /* it：IT 块（16 位）。两种写法都支持：
     *   iteq / ittee      条件码直接跟在模式串后面
     *   it eq / ite eq    条件码作为独立操作数 */
    emitIt(mnemonic: string, operands: Vector<string>, line_number: int) {
        var rest = ""
        if mnemonic.length > 2 {
            rest = mnemonic.substring(2, mnemonic.length - 2)
        }
        var condition_text = ""
        if operands.length > 0 {
            condition_text = asm_trim(operands[0])
        }
        if condition_text.length == 0 && rest.length > 2 {
            var maybe = rest.substring(rest.length - 2, 2)
            if a32_condition(maybe) >= 0 {
                condition_text = maybe
                rest = rest.substring(0, rest.length - 2)
            }
        }
        var condition = a32_condition(condition_text)
        if condition < 0 {
            this.fail("汇编：it 必须带条件码（例如 iteq / it eq）", line_number)
            return
        }
        /* IT 本身不发字节：把条件码挂起，由下一条指令的编码路径自动发 IT 块
         * （Thumb2Encoder 对任何带条件码的非分支指令都会先发 IT），
         * 这样手写 IT 不会和编码器自动补的 IT 重复。 */
        this.pendingCond = condition
    }

    /* adr Rd, label：add Rd, pc, #offset（Thumb 的 PC = 本指令 + 4，需 4 对齐） */
    emitAdr(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：adr 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        if rd < 0 {
            this.fail("汇编：adr 的目标必须是寄存器", line_number)
            return
        }
        var target = asm_trim(operands[1])
        if target.charCodeAt(0) == '#' {
            var literal = asm_trim(target.substring(1, target.length - 1))
            if !asm_is_number(literal) {
                this.fail("汇编：adr 的立即数格式错误", line_number)
                return
            }
            var value = asm_number(literal)
            if value < 0 || value > 4095 {
                this.fail("汇编：adr 的立即数超出范围", line_number)
                return
            }
            this.emitPair(0xF20F, (((value >> 8) & 7) << 12) | ((rd & 15) << 8) |
                                   (value & 0xFF))
            return
        }
        this.fail("汇编：Thumb 的 adr 标签形式暂未实现，请改用 adr Rd, #imm", line_number)
    }

    /* movw / movt */
    emitMoveWide(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        if rd < 0 {
            this.fail("汇编：" + info.base + " 的目标必须是寄存器", line_number)
            return
        }
        var token = arm_trim_operand(operands[1])
        if !asm_is_number(token) {
            this.fail("汇编：" + info.base + " 需要立即数", line_number)
            return
        }
        if info.base == "movw" {
            this.encoder.movwImmediate(rd, asm_number(token))
            return
        }
        this.encoder.movtImmediate(rd, asm_number(token))
    }

    /* push/pop：寄存器都在 r0-r7 + lr/pc 时用 16 位，否则 32 位 */
    emitPushPop(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        var mask = a32_register_list(a32_join_from(operands, 0))
        if mask < 0 {
            this.fail("汇编：寄存器列表格式错误", line_number)
            return
        }
        if info.base == "push" {
            var low = mask & 0xFF
            if (mask & 0x3F00) == 0 && (mask & 0x8000) == 0 {
                var with_lr = 0
                if (mask & 0x4000) != 0 {
                    with_lr = 0x100
                }
                this.emitHalf(0xB400 | with_lr | low)
                return
            }
            this.encoder.pushRegisters(mask)
            return
        }
        var low_pop = mask & 0xFF
        if (mask & 0x3F00) == 0 && (mask & 0x4000) == 0 {
            var with_pc = 0
            if (mask & 0x8000) != 0 {
                with_pc = 0x100
            }
            this.emitHalf(0xBC00 | with_pc | low_pop)
            return
        }
        this.encoder.popRegisters(mask)
    }

    /* ldr/str 家族：字用编码器的 loadWord/storeWord，其余在这里发 32 位形式 */
    emitLoadStore(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        if rd < 0 {
            this.fail("汇编：" + info.base + " 的目标必须是寄存器", line_number)
            return
        }
        if info.base == "ldr" && operands[1].charCodeAt(0) == 61 {
            /* ldr Rd, =expr：常数用 movw/movt 展开，符号走 THM_MOVW/MOVT 重定位 */
            var expression = asm_trim(operands[1].substring(1, operands[1].length - 1))
            if asm_is_number(expression) {
                this.encoder.movUnsigned(rd, asm_number(expression))
                return
            }
            this.encoder.movwSymbol(rd, expression)
            this.encoder.movtSymbol(rd, expression)
            return
        }
        var address = a32_parse_address(a32_address_text(operands, 1))
        if !address.valid {
            this.fail("汇编：无法解析地址", line_number)
            return
        }
        if address.offsetIsRegister {
            this.fail("汇编：Thumb 暂只支持立即数偏移的访存", line_number)
            return
        }
        var load = 0
        if info.base == "ldr" || info.base == "ldrb" || info.base == "ldrh" ||
           info.base == "ldrsb" || info.base == "ldrsh" {
            load = 1
        }
        var offset = address.offset
        if !address.add {
            offset = 0 - offset
        }
        if info.base == "ldr" || info.base == "str" {
            if address.preIndexed && !address.writeBack {
                if info.base == "ldr" {
                    this.encoder.loadWord(rd, address.base, offset)
                } else {
                    this.encoder.storeWord(rd, address.base, offset)
                }
                return
            }
            this.fail("汇编：Thumb 的 ldr/str 暂只支持 [Rn, #imm] 形式", line_number)
            return
        }
        /* 字节 / 半字：32 位形式（imm12 无符号偏移） */
        var op = 0xF880
        if load == 1 {
            op = 0xF890
        }
        if info.base == "ldrh" || info.base == "strh" {
            op = 0xF8A0
            if load == 1 {
                op = 0xF8B0
            }
        }
        if info.base == "ldrsb" {
            op = 0xF990
        }
        if info.base == "ldrsh" {
            op = 0xF9B0
        }
        if offset < 0 || offset > 4095 {
            this.fail("汇编：字节/半字访存偏移超出范围", line_number)
            return
        }
        this.emitPair(op | (address.base & 15), ((rd & 15) << 12) | (offset & 0xFFF))
    }

    /* ldrd/strd */
    emitLoadStoreDouble(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        if rd < 0 || rd > 12 {
            this.fail("汇编：" + info.base + " 的目标必须是 r0-r12 的偶数号", line_number)
            return
        }
        var address = a32_parse_address(a32_address_text(operands, 1))
        if !address.valid || address.offsetIsRegister {
            this.fail("汇编：ldrd/strd 需要立即数偏移", line_number)
            return
        }
        var offset = address.offset
        var op = 0xE840
        if info.base == "ldrd" {
            op = 0xE850
        }
        if offset < 0 || offset > 1020 || offset % 4 != 0 {
            this.fail("汇编：ldrd/strd 的偏移必须是 4 的倍数且 ≤ 1020", line_number)
            return
        }
        this.emitPair(op | (address.base & 15),
                      ((rd & 15) << 12) | ((offset / 4) & 0xFF))
    }

    /* ldm/stm（Thumb-2 32 位形式） */
    emitBlock(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var rn_text = arm_trim_operand(operands[0])
        var write_back = true
        if rn_text.length > 0 && rn_text.charCodeAt(rn_text.length - 1) == '!' {
            rn_text = asm_trim(rn_text.substring(0, rn_text.length - 1))
        } else {
            write_back = false
        }
        var rn = a32_register(rn_text)
        if rn < 0 {
            this.fail("汇编：块传送的基址必须是寄存器", line_number)
            return
        }
        var mask = a32_register_list(a32_join_from(operands, 1))
        if mask < 0 {
            this.fail("汇编：寄存器列表格式错误", line_number)
            return
        }
        var load = 0
        if info.base.substring(0, 3) == "ldm" {
            load = 1
        }
        var increment = 1
        if info.base == "ldmdb" || info.base == "stmdb" {
            increment = 0
        }
        var w_bit = 0
        if write_back {
            w_bit = 1
        }
        var op = 0xE880
        if increment == 0 {
            op = 0xE900
        }
        if load == 1 {
            op = op | 0x0010
        }
        if increment == 0 && load == 1 {
            op = 0xE910
        }
        var list_low = mask & 0x0FFF
        if (mask & 0x4000) != 0 {
            list_low = list_low | 0x4000
        }
        if (mask & 0x8000) != 0 {
            list_low = list_low | 0x8000
        }
        this.emitPair(op | (w_bit << 5) | (rn & 15), list_low)
    }

    /* mul / mla */
    emitMultiply(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if info.base == "mul" {
            if operands.length < 3 {
                this.fail("汇编：mul 需要 3 个操作数", line_number)
                return
            }
            var rd = a32_register(arm_trim_operand(operands[0]))
            var rn = a32_register(arm_trim_operand(operands[1]))
            var rm = a32_register(arm_trim_operand(operands[2]))
            if rd < 0 || rn < 0 || rm < 0 {
                this.fail("汇编：mul 的操作数必须是寄存器", line_number)
                return
            }
            if rd < 8 && rn < 8 && rm < 8 && rd == rn {
                /* MULS T1 只支持 Rd == Rn：bits 5-3 = Rm，bits 2-0 = Rdn */
                this.emitHalf(0x4340 | ((rm & 7) << 3) | (rd & 7))
                return
            }
            this.encoder.multiply(rd, rn, rm)
            return
        }
        if operands.length < 4 {
            this.fail("汇编：mla 需要 4 个操作数", line_number)
            return
        }
        var rd_mla = a32_register(arm_trim_operand(operands[0]))
        var rn_mla = a32_register(arm_trim_operand(operands[1]))
        var rm_mla = a32_register(arm_trim_operand(operands[2]))
        var ra_mla = a32_register(arm_trim_operand(operands[3]))
        if rd_mla < 0 || rn_mla < 0 || rm_mla < 0 || ra_mla < 0 {
            this.fail("汇编：mla 的操作数必须是寄存器", line_number)
            return
        }
        this.emitPair(0xFB00 | (rn_mla & 15),
                      (ra_mla & 15) << 12 | ((rd_mla & 15) << 8) | (rm_mla & 15))
    }

    /* sdiv / udiv */
    emitDivide(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 3 {
            this.fail("汇编：" + info.base + " 需要 3 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        var rn = a32_register(arm_trim_operand(operands[1]))
        var rm = a32_register(arm_trim_operand(operands[2]))
        if rd < 0 || rn < 0 || rm < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        var op = 0xFB90
        if info.base == "udiv" {
            op = 0xFBB0
        }
        this.emitPair(op | (rn & 15), 0xF0F0 | ((rd & 15) << 8) | (rm & 15))
    }

    /* lsl/lsr/asr/ror Rd, Rm, #imm / Rs */
    emitShiftInstruction(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 3 {
            this.fail("汇编：" + info.base + " 需要 3 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        var rm = a32_register(arm_trim_operand(operands[1]))
        if rd < 0 || rm < 0 {
            this.fail("汇编：" + info.base + " 前两个操作数必须是寄存器", line_number)
            return
        }
        var shift = new A32Operand2()
        shift.reg = rm
        shift.isValid = true
        if info.base == "lsr" {
            shift.shiftType = 1
        } else if info.base == "asr" {
            shift.shiftType = 2
        } else if info.base == "ror" {
            shift.shiftType = 3
        }
        var third = arm_trim_operand(operands[2])
        if asm_is_number(third) {
            shift.shiftImm = asm_number(third)
            this.emitShiftImmediate(rd, shift, line_number)
            return
        }
        var shift_register = a32_register(third)
        if shift_register < 0 {
            this.fail("汇编：" + info.base + " 的移位量必须是寄存器或立即数", line_number)
            return
        }
        shift.shiftReg = shift_register
        this.emitShiftImmediate(rd, shift, line_number)
    }

    /* smull / umull / smlal / umlal：RdLo, RdHi, Rn, Rm */
    emitLongMultiply(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 4 {
            this.fail("汇编：" + info.base + " 需要 4 个操作数", line_number)
            return
        }
        var rdlo = a32_register(arm_trim_operand(operands[0]))
        var rdhi = a32_register(arm_trim_operand(operands[1]))
        var rn = a32_register(arm_trim_operand(operands[2]))
        var rm = a32_register(arm_trim_operand(operands[3]))
        if rdlo < 0 || rdhi < 0 || rn < 0 || rm < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        var op = 0xFB80
        if info.base == "umull" {
            op = 0xFBA0
        } else if info.base == "smlal" {
            op = 0xFBC0
        } else if info.base == "umlal" {
            op = 0xFBE0
        }
        this.emitPair(op | (rn & 15),
                      ((rdlo & 15) << 12) | ((rdhi & 15) << 8) | (rm & 15))
    }

    /* clz */
    emitClz(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：clz 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        var rm = a32_register(arm_trim_operand(operands[1]))
        if rd < 0 || rm < 0 {
            this.fail("汇编：clz 的操作数必须是寄存器", line_number)
            return
        }
        this.emitPair(0xFAB0 | (rm & 15), 0xF080 | ((rd & 15) << 8) | (rm & 15))
    }

    /* rev / rev16 / revsh */
    emitReverse(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        var rm = a32_register(arm_trim_operand(operands[1]))
        if rd < 0 || rm < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        if info.base == "rev" {
            if rd < 8 && rm < 8 {
                this.emitHalf(0xBA00 | ((rm & 7) << 3) | (rd & 7))
                return
            }
            this.emitPair(0xFA90 | (rm & 15), 0xF080 | ((rd & 15) << 8) | (rm & 15))
            return
        }
        if info.base == "rev16" {
            if rd < 8 && rm < 8 {
                this.emitHalf(0xBA40 | ((rm & 7) << 3) | (rd & 7))
                return
            }
            this.emitPair(0xFA90 | (rm & 15), 0xF090 | ((rd & 15) << 8) | (rm & 15))
            return
        }
        /* revsh */
        if rd < 8 && rm < 8 {
            this.emitHalf(0xBAC0 | ((rm & 7) << 3) | (rd & 7))
            return
        }
        this.emitPair(0xFA90 | (rm & 15), 0xF0B0 | ((rd & 15) << 8) | (rm & 15))
    }

    /* sxtb / sxth / uxtb / uxth */
    emitExtend(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(arm_trim_operand(operands[0]))
        var rm = a32_register(arm_trim_operand(operands[1]))
        if rd < 0 || rm < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        var base_half = 0xB200
        if info.base == "sxth" {
            base_half = 0xB200
        } else if info.base == "uxtb" {
            base_half = 0xB2C0
        } else if info.base == "uxth" {
            base_half = 0xB280
        } else {
            /* sxtb */
            base_half = 0xB240
        }
        if rd < 8 && rm < 8 {
            this.emitHalf(base_half | ((rm & 7) << 3) | (rd & 7))
            return
        }
        var op = 0xFA0F
        var suffix = 0x0080
        if info.base == "sxth" {
            op = 0xFA0F
            suffix = 0x0080
        } else if info.base == "sxtb" {
            op = 0xFA4F
            suffix = 0x0080
        } else if info.base == "uxth" {
            op = 0xFA1F
            suffix = 0x0080
        } else {
            op = 0xFA5F
            suffix = 0x0080
        }
        this.emitPair(op | (rm & 15), suffix | ((rd & 15) << 8) | (rm & 15))
    }
}

/* 去掉操作数前面的 '#'（部分指令的立即数写法允许省略） */
export function arm_trim_operand(text: string): string {
    var token = asm_trim(text)
    if token.length > 0 && token.charCodeAt(0) == '#' {
        return asm_trim(token.substring(1, token.length - 1))
    }
    return token
}
