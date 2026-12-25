// ============================================================================
// compiler / backend —— loongarch（LoongArch64，小端）手写汇编器
//
// 语法（GNU as 的 LoongArch 方言，寄存器可写 $a0 / a0 / $r4）：
//   段：   .text / .data / .rodata / .section
//   声明： .globl / .global / .extern / .type / .size / .align / .p2align（信息性）
//   数据： .byte / .half / .word / .long / .dword / .quad
//          .ascii / .asciz / .string / .zero / .space
//   算术： add.d sub.d and or xor nor slt sltu mul.d div.d mod.d
//   立即数：addi.d slti sltui andi ori xori lu12i.w lu32i.d lu52i.d
//   移位： slli.d srli.d srai.d slli.w srli.w srai.w（立即数）、sll.d srl.d sra.d（寄存器）
//   访存： ld.b ld.h ld.w ld.d ld.bu ld.hu ld.wu st.b st.h st.w st.d
//   控制： beq bne blt bge bltu bgeu b bl jirl
//   其它： nop syscall break
//   伪指令： li.d / la / la.local / move / not / neg / ret / bnez / beqz
// ============================================================================

/* 分支回填记录 */
import "backend/x86" { asm_find_colon, asm_is_number, asm_number, asm_split_operands, asm_strip_comment, asm_trim, asm_word_end }
import "semantic" { SemanticContext }

export class La64AsmFixup {
    var position: int = 0
    var baseWord: int = 0
    /* 0 = 16 位条件分支，1 = 26 位 b */
    var kind: int = 0
    var label: string = ""

    init(position: int, base_word: int, kind: int, label: string) {
        this.position = position
        this.baseWord = base_word
        this.kind = kind
        this.label = label
    }
}

/* 寄存器名 → 编号 */
export function la64_register_number(name: string): int {
    var text = asm_trim(name)
    if text.length == 0 {
        return -1
    }
    if text.charCodeAt(0) == '$' {
        text = asm_trim(text.substring(1, text.length - 1))
    }
    if text.length > 1 && text.charCodeAt(0) == 'r' {
        var digits = text.substring(1, text.length - 1)
        if asm_is_number(digits) {
            var number = asm_number(digits)
            if number >= 0 && number <= 31 {
                return number
            }
            return -1
        }
    }
    if text == "zero" {
        return La64Reg.Zero
    }
    if text == "ra" {
        return La64Reg.Ra
    }
    if text == "tp" {
        return La64Reg.Tp
    }
    if text == "sp" {
        return La64Reg.Sp
    }
    if text == "fp" {
        return La64Reg.Fp
    }
    if text.length == 2 {
        var head = text.charCodeAt(0)
        var digit = text.charCodeAt(1) - 48
        var single = text.substring(1, 1)
        if single == "0" || single == "1" || single == "2" || single == "3" ||
           single == "4" || single == "5" || single == "6" || single == "7" ||
           single == "8" || single == "9" {
            if head == 'a' {
                /* a0-a7 */
                if digit < 8 {
                    return La64Reg.A0 + digit
                }
            }
            if head == 't' {
                /* t0-t8 */
                if digit < '\t' {
                    return La64Reg.T0 + digit
                }
            }
            if head == 's' {
                /* s0-s8 */
                if digit < '\t' {
                    return La64Reg.S0 + digit
                }
            }
        }
    }
    return -1
}

export class La64AsmAssembler {
    var context: SemanticContext
    var sourcePath: string
    var text: string
    var image: La64CodeGenerator
    var encoder: La64Encoder
    var errors: int = 0
    var currentSection: int = 0
    var symbolSections: Map<string, int> = new Map<string, int>()
    var fixups: Vector<La64AsmFixup>

    init(context: SemanticContext, source_path: string, text_content: string,
         image: La64CodeGenerator) {
        this.context = context
        this.sourcePath = source_path
        this.text = text_content
        this.image = image
        this.encoder = image.encoder
        this.errors = 0
        this.currentSection = 0
        this.symbolSections = new Map<string, int>()
        this.fixups = []
    }

    assemble(): bool {
        var lines = this.text.split("\n")
        this.text = ""
        var line_index = 0
        while line_index < lines.length {
            var raw = lines[line_index]
            line_index += 1
            var line = asm_trim(asm_strip_comment(raw))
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
        return this.image.emitter.position()
    }

    /* 数据字节按当前段写进 .text 或 .rodata */
    emitDataByte(value: int) {
        if this.currentSection == 0 {
            this.image.emitter.emitByte(value & 0xFF)
            return
        }
        this.image.dataEmitter.emitByte(value & 0xFF)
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
            this.image.emitter.bindLabel(name)
            if name.length < 2 || name.substring(0, 2) != ".L" {
                this.image.functionOffsets.set(name, offset)
            }
        } else {
            this.image.dataEmitter.bindLabel(name)
        }
        this.symbolSections.set(name, this.currentSection)
    }

    resolveFixups() {
        for fixup in this.fixups {
            var target = this.image.emitter.labelOffset(fixup.label)
            if target < 0 {
                this.fail("汇编：未定义的标签 '" + fixup.label + "'", 0)
                continue
            }
            var word_offset = (target - fixup.position) / 4
            var word = fixup.baseWord
            if fixup.kind == 0 {
                if word_offset < -32768 || word_offset > 32767 {
                    this.fail("汇编：分支超出 ±128KB 范围 '" + fixup.label + "'", 0)
                }
                word = (fixup.baseWord & 0xFC0003FF) | ((word_offset & 0xFFFF) << 10)
            } else {
                if word_offset < -33554432 || word_offset > 33554431 {
                    this.fail("汇编：跳转超出 ±128MB 范围 '" + fixup.label + "'", 0)
                }
                var value = word_offset & 0x3FFFFFF
                word = (fixup.baseWord & 0xFC000000) | (value & 0xFFFF) |
                       (((value >> 16) & 0x3FF) << 16)
            }
            this.image.emitter.patchInt32(fixup.position, word)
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
           name == ".type" || name == ".size" || name == ".ent" || name == ".end" ||
           name == ".option" || name == ".abicalls" || name == ".set" {
            return
        }
        if name == ".byte" {
            this.emitDataValues(rest, 1, line_number)
            return
        }
        if name == ".half" || name == ".short" {
            this.emitDataValues(rest, 2, line_number)
            return
        }
        if name == ".word" || name == ".long" {
            this.emitDataValues(rest, 4, line_number)
            return
        }
        if name == ".dword" || name == ".quad" {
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
        if name == ".align" || name == ".p2align" {
            if asm_is_number(rest) {
                var alignment = asm_number(rest)
                if alignment > 1 {
                    while this.position() % alignment != 0 {
                        this.emitDataByte(0)
                    }
                }
            }
            return
        }
        if name == ".zero" || name == ".space" {
            if asm_is_number(rest) {
                var count = asm_number(rest)
                var index = 0
                while index < count {
                    this.emitDataByte(0)
                    index += 1
                }
            }
            return
        }
        this.fail("汇编：暂不支持的伪指令 '" + name + "'", line_number)
    }

    emitDataValues(rest: string, width: int, line_number: int) {
        var values = asm_split_operands(rest)
        for value_text in values {
            if !asm_is_number(value_text) {
                this.fail("汇编：数据伪指令的操作数必须是整数 '" + value_text + "'",
                          line_number)
                continue
            }
            var value = asm_number(value_text)
            var byte_index = 0
            while byte_index < width {
                this.emitDataByte((value >> (byte_index * 8)) & 255)
                byte_index += 1
            }
        }
    }

    emitString(rest: string, zero_terminated: bool, line_number: int) {
        var literal = asm_trim(rest)
        if literal.length < 2 || literal.charCodeAt(0) != '"' {
            this.fail("汇编：字符串伪指令需要双引号字符串", line_number)
            return
        }
        var index = 1
        while index < literal.length {
            var code = literal.charCodeAt(index)
            if code == '"' {
                break
            }
            if code == '\\' && index + 1 < literal.length {
                var escaped = literal.charCodeAt(index + 1)
                if escaped == 'n' {
                    this.emitDataByte(10)
                } else if escaped == 't' {
                    this.emitDataByte(9)
                } else if escaped == 'r' {
                    this.emitDataByte(13)
                } else if escaped == '0' {
                    this.emitDataByte(0)
                } else {
                    this.emitDataByte(escaped)
                }
                index += 2
                continue
            }
            this.emitDataByte(code)
            index += 1
        }
        if zero_terminated {
            this.emitDataByte(0)
        }
    }

    /* ------------------------------------------------------------ 操作数 */

    registerOperand(text_value: string, line_number: int): int {
        var number = la64_register_number(text_value)
        if number < 0 {
            this.fail("汇编：无法识别的寄存器 '" + text_value + "'", line_number)
            return 0
        }
        return number
    }

    immediateOperand(text_value: string, line_number: int): int {
        var trimmed = asm_trim(text_value)
        if trimmed.startsWith("%") {
            return 0
        }
        if !asm_is_number(trimmed) {
            this.fail("汇编：无法解析的立即数 '" + text_value + "'", line_number)
            return 0
        }
        return asm_number(trimmed)
    }

    /* ------------------------------------------------------------ 指令分发 */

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
        if mnemonic == "nop" {
            this.encoder.nop()
            return
        }
        if mnemonic == "syscall" {
            var code = 0
            if operands.length == 1 {
                code = this.immediateOperand(operands[0], line_number)
            }
            this.encoder.syscallWord(code)
            return
        }
        if mnemonic == "break" {
            var break_code = 0
            if operands.length == 1 {
                break_code = this.immediateOperand(operands[0], line_number)
            }
            this.encoder.breakWord(break_code)
            return
        }
        if mnemonic == "ret" {
            this.encoder.returnToRa()
            return
        }
        /* ---- 伪指令 ---- */
        if mnemonic == "li.d" || mnemonic == "li" {
            if operands.length != 2 {
                this.fail("汇编：li 需要两个操作数", line_number)
                return
            }
            this.encoder.loadConst(this.registerOperand(operands[0], line_number),
                                   this.immediateOperand(operands[1], line_number))
            return
        }
        if mnemonic == "la" || mnemonic == "la.local" || mnemonic == "la.pcrel" {
            if operands.length != 2 {
                this.fail("汇编：la 需要两个操作数", line_number)
                return
            }
            var target_register = this.registerOperand(operands[0], line_number)
            this.image.relocations.push(new La64Relocation(this.position(),
                                                           La64RelocKind.LrkAddress,
                                                           asm_trim(operands[1])))
            this.encoder.word(this.encoder.encode20(La64Op20.Pcalau12i, target_register, 0))
            this.encoder.addImmediate(target_register, target_register, 0)
            return
        }
        if mnemonic == "move" {
            if operands.length != 2 {
                this.fail("汇编：move 需要两个操作数", line_number)
                return
            }
            this.encoder.addImmediate(this.registerOperand(operands[0], line_number),
                                      this.registerOperand(operands[1], line_number), 0)
            return
        }
        if mnemonic == "not" {
            if operands.length != 2 {
                this.fail("汇编：not 需要两个操作数", line_number)
                return
            }
            this.encoder.norRegs(this.registerOperand(operands[0], line_number),
                                 this.registerOperand(operands[1], line_number),
                                 La64Reg.Zero)
            return
        }
        if mnemonic == "neg" {
            if operands.length != 2 {
                this.fail("汇编：neg 需要两个操作数", line_number)
                return
            }
            this.encoder.subRegs(this.registerOperand(operands[0], line_number),
                                 La64Reg.Zero,
                                 this.registerOperand(operands[1], line_number))
            return
        }
        /* ---- 跳转与分支 ---- */
        if mnemonic == "b" {
            if operands.length != 1 {
                this.fail("汇编：b 需要一个标签", line_number)
                return
            }
            var base_word = this.encoder.encode26(La64OpBr.B, 0)
            var position = this.position()
            this.encoder.word(base_word)
            this.fixups.push(new La64AsmFixup(position, base_word, 1, asm_trim(operands[0])))
            return
        }
        if mnemonic == "bl" {
            if operands.length != 1 {
                this.fail("汇编：bl 需要一个符号", line_number)
                return
            }
            this.image.relocations.push(new La64Relocation(this.position(),
                                                           La64RelocKind.LrkCall,
                                                           asm_trim(operands[0])))
            this.encoder.branchLinkRelative(0)
            return
        }
        if mnemonic == "jirl" {
            if operands.length != 3 {
                this.fail("汇编：jirl 需要三个操作数", line_number)
                return
            }
            this.encoder.jumpRegister(this.registerOperand(operands[0], line_number),
                                      this.registerOperand(operands[1], line_number),
                                      this.immediateOperand(operands[2], line_number) / 4)
            return
        }
        if mnemonic == "beq" || mnemonic == "bne" || mnemonic == "blt" ||
           mnemonic == "bge" || mnemonic == "bltu" || mnemonic == "bgeu" {
            if operands.length != 3 {
                this.fail("汇编：" + mnemonic + " 需要三个操作数", line_number)
                return
            }
            var left = this.registerOperand(operands[0], line_number)
            var right = this.registerOperand(operands[1], line_number)
            this.emitBranch(mnemonic, left, right, operands[2])
            return
        }
        if mnemonic == "beqz" || mnemonic == "bnez" {
            if operands.length != 2 {
                this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
                return
            }
            var subject = this.registerOperand(operands[0], line_number)
            var kind = "beq"
            if mnemonic == "bnez" {
                kind = "bne"
            }
            this.emitBranch(kind, subject, La64Reg.Zero, operands[1])
            return
        }
        /* ---- 三寄存器算术 ---- */
        if this.emitArithmetic(mnemonic, operands, line_number) {
            return
        }
        /* ---- 立即数 / 移位 ---- */
        if this.emitImmediate(mnemonic, operands, line_number) {
            return
        }
        /* ---- 访存 ---- */
        if this.emitLoadStore(mnemonic, operands, line_number) {
            return
        }
        this.fail("汇编：暂不支持的指令 '" + mnemonic + "'", line_number)
    }

    emitBranch(mnemonic: string, left: int, right: int, label_text: string) {
        var opcode = La64OpBr.Beq
        if mnemonic == "bne" {
            opcode = La64OpBr.Bne
        } else if mnemonic == "blt" {
            opcode = La64OpBr.Blt
        } else if mnemonic == "bge" {
            opcode = La64OpBr.Bge
        } else if mnemonic == "bltu" {
            opcode = La64OpBr.Bltu
        } else if mnemonic == "bgeu" {
            opcode = La64OpBr.Bgeu
        }
        var base_word = this.encoder.encode16(opcode, left, right, 0)
        var position = this.position()
        this.encoder.word(base_word)
        this.fixups.push(new La64AsmFixup(position, base_word, 0, asm_trim(label_text)))
    }

    emitArithmetic(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var known = mnemonic == "add.d" || mnemonic == "sub.d" || mnemonic == "and" ||
                    mnemonic == "or" || mnemonic == "xor" || mnemonic == "nor" ||
                    mnemonic == "slt" || mnemonic == "sltu" || mnemonic == "mul.d" ||
                    mnemonic == "div.d" || mnemonic == "mod.d" || mnemonic == "sll.d" ||
                    mnemonic == "srl.d" || mnemonic == "sra.d"
        if !known {
            return false
        }
        if operands.length != 3 {
            this.fail("汇编：" + mnemonic + " 需要三个操作数", line_number)
            return true
        }
        var rd = this.registerOperand(operands[0], line_number)
        var rj = this.registerOperand(operands[1], line_number)
        var rk = this.registerOperand(operands[2], line_number)
        if mnemonic == "add.d" {
            this.encoder.addRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "sub.d" {
            this.encoder.subRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "and" {
            this.encoder.andRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "or" {
            this.encoder.orRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "xor" {
            this.encoder.xorRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "nor" {
            this.encoder.norRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "slt" {
            this.encoder.sltRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "sltu" {
            this.encoder.sltuRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "mul.d" {
            this.encoder.mulRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "div.d" {
            this.encoder.divRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "mod.d" {
            this.encoder.modRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "sll.d" {
            this.encoder.shiftLeftRegs(rd, rj, rk)
            return true
        }
        if mnemonic == "srl.d" {
            this.encoder.shiftRightRegs(rd, rj, rk)
            return true
        }
        this.encoder.shiftArithRegs(rd, rj, rk)
        return true
    }

    emitImmediate(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var shift_imm = mnemonic == "slli.d" || mnemonic == "srli.d" ||
                        mnemonic == "srai.d" || mnemonic == "slli.w" ||
                        mnemonic == "srli.w" || mnemonic == "srai.w"
        if shift_imm {
            if operands.length != 3 {
                this.fail("汇编：" + mnemonic + " 需要三个操作数", line_number)
                return true
            }
            var rd = this.registerOperand(operands[0], line_number)
            var rj = this.registerOperand(operands[1], line_number)
            var amount = this.immediateOperand(operands[2], line_number)
            if mnemonic == "slli.d" {
                this.encoder.shiftLeftImm(rd, rj, amount)
                return true
            }
            if mnemonic == "srli.d" {
                this.encoder.shiftRightImm(rd, rj, amount)
                return true
            }
            if mnemonic == "srai.d" {
                this.encoder.shiftArithImm(rd, rj, amount)
                return true
            }
            /* 32 位移位：opcode 0x81/0x89/0x91 */
            var opcode = La64OpShift.SlliW
            if mnemonic == "srli.w" {
                opcode = La64OpShift.SrliW
            } else if mnemonic == "srai.w" {
                opcode = La64OpShift.SraiW
            }
            this.encoder.word(this.encoder.encode5(opcode, rd, rj, amount))
            return true
        }
        var known = mnemonic == "addi.d" || mnemonic == "slti" || mnemonic == "sltui" ||
                    mnemonic == "andi" || mnemonic == "ori" || mnemonic == "xori" ||
                    mnemonic == "lu12i.w" || mnemonic == "lu32i.d" || mnemonic == "lu52i.d"
        if !known {
            return false
        }
        if mnemonic == "lu12i.w" || mnemonic == "lu32i.d" {
            if operands.length != 2 {
                this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
                return true
            }
            var target = this.registerOperand(operands[0], line_number)
            var immediate = this.immediateOperand(operands[1], line_number)
            var opcode = La64Op20.Lu12iW
            if mnemonic == "lu32i.d" {
                opcode = La64Op20.Lu32iD
            }
            this.encoder.word(this.encoder.encode20(opcode, target, immediate))
            return true
        }
        if operands.length != 3 {
            this.fail("汇编：" + mnemonic + " 需要三个操作数", line_number)
            return true
        }
        var rd = this.registerOperand(operands[0], line_number)
        var rj = this.registerOperand(operands[1], line_number)
        var value = this.immediateOperand(operands[2], line_number)
        if mnemonic == "addi.d" {
            this.encoder.addImmediate(rd, rj, value)
            return true
        }
        if mnemonic == "slti" {
            this.encoder.word(this.encoder.encode12(La64Op12.Slti, rd, rj, value))
            return true
        }
        if mnemonic == "sltui" {
            this.encoder.sltiuImmediate(rd, rj, value)
            return true
        }
        if mnemonic == "andi" {
            this.encoder.andImmediate(rd, rj, value)
            return true
        }
        if mnemonic == "ori" {
            this.encoder.orImmediate(rd, rj, value)
            return true
        }
        if mnemonic == "xori" {
            this.encoder.xorImmediate(rd, rj, value)
            return true
        }
        this.encoder.word(this.encoder.encode12(La64Op12.Lu52iD, rd, rj, value))
        return true
    }

    emitLoadStore(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var known = mnemonic == "ld.b" || mnemonic == "ld.h" || mnemonic == "ld.w" ||
                    mnemonic == "ld.d" || mnemonic == "ld.bu" || mnemonic == "ld.hu" ||
                    mnemonic == "ld.wu" || mnemonic == "st.b" || mnemonic == "st.h" ||
                    mnemonic == "st.w" || mnemonic == "st.d"
        if !known {
            return false
        }
        if operands.length != 3 {
            this.fail("汇编：" + mnemonic + " 需要三个操作数（rd, rj, 偏移）", line_number)
            return true
        }
        var rd = this.registerOperand(operands[0], line_number)
        var rj = this.registerOperand(operands[1], line_number)
        var offset = this.immediateOperand(operands[2], line_number)
        if mnemonic == "ld.b" {
            this.encoder.loadByte(rd, rj, offset)
            return true
        }
        if mnemonic == "ld.h" {
            this.encoder.loadHalf(rd, rj, offset)
            return true
        }
        if mnemonic == "ld.w" {
            this.encoder.loadWord(rd, rj, offset)
            return true
        }
        if mnemonic == "ld.d" {
            this.encoder.loadDouble(rd, rj, offset)
            return true
        }
        if mnemonic == "ld.bu" {
            this.encoder.loadByteUnsigned(rd, rj, offset)
            return true
        }
        if mnemonic == "ld.hu" {
            this.encoder.loadHalfUnsigned(rd, rj, offset)
            return true
        }
        if mnemonic == "ld.wu" {
            this.encoder.loadWordUnsigned(rd, rj, offset)
            return true
        }
        if mnemonic == "st.b" {
            this.encoder.storeByte(rd, rj, offset)
            return true
        }
        if mnemonic == "st.h" {
            this.encoder.storeHalf(rd, rj, offset)
            return true
        }
        if mnemonic == "st.w" {
            this.encoder.storeWord(rd, rj, offset)
            return true
        }
        this.encoder.storeDouble(rd, rj, offset)
        return true
    }
}
