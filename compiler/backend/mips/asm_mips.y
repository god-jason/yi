// ============================================================================
// compiler / backend —— mips（mips32 r2 o32 / mips64 r2 n64，小端）手写汇编器
//
// 与 asm_riscv.y 同一套骨架：输入 .s，输出 ELF 目标文件（ELF32 / ELF64 随架构），
// 机器码写进 MipsCodeGenerator 的缓冲，复用它的重定位与写出逻辑。
//
// 语法（GNU as 的 MIPS 方言，寄存器可写 $t0 / t0 / $8）：
//   段：   .text / .data / .rodata / .section
//   声明： .globl / .global / .extern / .ent / .end / .set / .frame（仅信息性）
//   数据： .byte / .half / .word / .long / .dword / .quad
//          .ascii / .asciz / .string / .zero / .space / .align
//   指令： 算术 addu/daddu subu/dsubu addiu/daddiu addi and or xor nor slt sltu
//          andi ori xori slti sltiu lui
//          移位 sll srl sra dsll dsrl dsra dsll32 dsrl32 dsra32 sllv srlv srav
//               dsllv dsrlv dsrav
//          乘除 mult multu div divu dmult dmultu ddiv ddivu mfhi mflo
//          访存 lb lbu lh lhu lw lwu ld sb sh sw sd
//          分支 beq bne beqz bnez blez bgtz bltz bgez b
//          跳转 j jal jr jalr
//          其它 nop syscall break
//   伪指令： li / la / move / not / neg / mul / div / rem / bal / ret
//
// 延迟槽：本汇编器统一"自动补 nop"（分支、跳转、调用之后都补一条），
//          因此手写源码里不需要自己写延迟槽；写了也只是多一条 nop。
// ============================================================================

/* 汇编器自己的分支回填记录（函数内标签，直接算相对偏移） */
import "backend/x86" { asm_find_colon, asm_is_number, asm_number, asm_split_operands, asm_strip_comment, asm_trim, asm_word_end }
import "semantic" { SemanticContext }

export class MipsAsmFixup {
    var position: int = 0
    var baseWord: int = 0
    var label: string = ""

    init(position: int, base_word: int, label: string) {
        this.position = position
        this.baseWord = base_word
        this.label = label
    }
}

/* 寄存器名 → 编号（去掉 $ 前缀；接受 zero/at/v0/v1/a0-a3/t0-t9/s0-s7/k0/k1/gp/sp/fp/ra 与数字） */
export function mips_register_number(name: string): int {
    var text = asm_trim(name)
    if text.length == 0 {
        return -1
    }
    if text.charCodeAt(0) == '$' {
        text = asm_trim(text.substring(1, text.length - 1))
    }
    if asm_is_number(text) {
        var number = asm_number(text)
        if number >= 0 && number <= 31 {
            return number
        }
        return -1
    }
    if text == "zero" {
        return MipsReg.Zero
    }
    if text == "at" {
        return MipsReg.At
    }
    if text == "v0" {
        return MipsReg.V0
    }
    if text == "v1" {
        return MipsReg.V1
    }
    if text == "a0" {
        return MipsReg.A0
    }
    if text == "a1" {
        return MipsReg.A1
    }
    if text == "a2" {
        return MipsReg.A2
    }
    if text == "a3" {
        return MipsReg.A3
    }
    if text == "t0" {
        return MipsReg.T0
    }
    if text == "t1" {
        return MipsReg.T1
    }
    if text == "t2" {
        return MipsReg.T2
    }
    if text == "t3" {
        return MipsReg.T3
    }
    if text == "t4" {
        return MipsReg.T4
    }
    if text == "t5" {
        return MipsReg.T5
    }
    if text == "t6" {
        return MipsReg.T6
    }
    if text == "t7" {
        return MipsReg.T7
    }
    if text == "t8" {
        return MipsReg.T8
    }
    if text == "t9" {
        return MipsReg.T9
    }
    if text == "s0" {
        return MipsReg.S0
    }
    if text == "s1" {
        return MipsReg.S1
    }
    if text == "s2" {
        return MipsReg.S2
    }
    if text == "s3" {
        return MipsReg.S3
    }
    if text == "s4" {
        return MipsReg.S4
    }
    if text == "s5" {
        return MipsReg.S5
    }
    if text == "s6" {
        return MipsReg.S6
    }
    if text == "s7" {
        return MipsReg.S7
    }
    if text == "k0" {
        return MipsReg.K0
    }
    if text == "k1" {
        return MipsReg.K1
    }
    if text == "gp" {
        return MipsReg.Gp
    }
    if text == "sp" {
        return MipsReg.Sp
    }
    if text == "fp" || text == "s8" {
        return MipsReg.Fp
    }
    if text == "ra" {
        return MipsReg.Ra
    }
    return -1
}

export class MipsAsmAssembler {
    var context: SemanticContext
    var sourcePath: string
    var text: string
    var image: MipsCodeGenerator
    var encoder: MipsEncoder
    var errors: int = 0
    var currentSection: int = 0
    var symbolSections: Map<string, int> = new Map<string, int>()
    var fixups: Vector<MipsAsmFixup>
    /* 上一条指令已经自动补过延迟槽 nop：源码里再写一条 nop 时不再重复发射 */
    var pendingDelay: bool = false

    init(context: SemanticContext, source_path: string, text_content: string,
         image: MipsCodeGenerator) {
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

    /* 分支回填：相对"分支指令 + 4"，单位是字 */
    resolveFixups() {
        for fixup in this.fixups {
            var target = this.image.emitter.labelOffset(fixup.label)
            if target < 0 {
                this.fail("汇编：未定义的分支标签 '" + fixup.label + "'", 0)
                continue
            }
            var delta = (target - (fixup.position + 4)) / 4
            if delta < -32768 || delta > 32767 {
                this.fail("汇编：分支超出 ±128KB 范围 '" + fixup.label + "'", 0)
            }
            this.image.emitter.patchInt32(fixup.position,
                                          (fixup.baseWord & 0xFFFF0000) | (delta & 0xFFFF))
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
        if name == ".data" || name == ".section" {
            this.currentSection = 1
            return
        }
        if name == ".rodata" {
            this.currentSection = 1
            return
        }
        if name == ".globl" || name == ".global" || name == ".extern" ||
           name == ".ent" || name == ".end" || name == ".set" || name == ".frame" ||
           name == ".abicalls" || name == ".option" || name == ".nan" {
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

    /* 寄存器操作数（失败返回 -1 并报错） */
    registerOperand(text_value: string, line_number: int): int {
        var number = mips_register_number(text_value)
        if number < 0 {
            this.fail("汇编：无法识别的寄存器 '" + text_value + "'", line_number)
            return 0
        }
        return number
    }

    /* 立即数操作数：支持十进制/十六进制，以及 %hi(sym) / %lo(sym) */
    immediateOperand(text_value: string, line_number: int): int {
        var trimmed = asm_trim(text_value)
        if trimmed.startsWith("%hi(") || trimmed.startsWith("%lo(") {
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
        /* 上一条分支/跳转已自动补过延迟槽：源码里的 nop 视为那条延迟槽 */
        if this.pendingDelay {
            this.pendingDelay = false
            if mnemonic == "nop" {
                return
            }
        }
        if mnemonic == "nop" {
            this.encoder.nop()
            return
        }
        if mnemonic == "syscall" {
            this.encoder.syscallWord()
            return
        }
        if mnemonic == "break" {
            var code = 0
            if operands.length == 1 {
                code = this.immediateOperand(operands[0], line_number)
            }
            this.encoder.breakWord(code)
            return
        }
        /* ---- 伪指令 ---- */
        if mnemonic == "li" {
            if operands.length != 2 {
                this.fail("汇编：li 需要两个操作数", line_number)
                return
            }
            var target = this.registerOperand(operands[0], line_number)
            /* %hi(sym) / %lo(sym) 只用于 la 的展开，这里按 0 处理 */
            this.encoder.loadImm(target, this.immediateOperand(operands[1], line_number))
            return
        }
        if mnemonic == "la" {
            if operands.length != 2 {
                this.fail("汇编：la 需要两个操作数", line_number)
                return
            }
            var target_register = this.registerOperand(operands[0], line_number)
            var symbol_text = asm_trim(operands[1])
            this.image.relocations.push(new MipsRelocation(this.position(),
                                                           MipsRelocKind.MrkAddress, symbol_text))
            this.encoder.loadUpper(target_register, 0)
            this.encoder.addImmediate(target_register, target_register, 0)
            return
        }
        if mnemonic == "move" {
            if operands.length != 2 {
                this.fail("汇编：move 需要两个操作数", line_number)
                return
            }
            this.encoder.moveReg(this.registerOperand(operands[0], line_number),
                                 this.registerOperand(operands[1], line_number))
            return
        }
        if mnemonic == "not" {
            if operands.length != 2 {
                this.fail("汇编：not 需要两个操作数", line_number)
                return
            }
            this.encoder.notReg(this.registerOperand(operands[0], line_number),
                                this.registerOperand(operands[1], line_number))
            return
        }
        if mnemonic == "neg" {
            if operands.length != 2 {
                this.fail("汇编：neg 需要两个操作数", line_number)
                return
            }
            this.encoder.negReg(this.registerOperand(operands[0], line_number),
                                this.registerOperand(operands[1], line_number))
            return
        }
        if mnemonic == "mul" {
            if operands.length != 3 {
                this.fail("汇编：mul 需要三个操作数", line_number)
                return
            }
            var mul_dest = this.registerOperand(operands[0], line_number)
            this.encoder.multiplyHiLo(this.registerOperand(operands[1], line_number),
                                      this.registerOperand(operands[2], line_number))
            this.encoder.moveFromLo(mul_dest)
            return
        }
        if mnemonic == "div" || mnemonic == "rem" {
            if operands.length == 2 {
                /* 真正的 div/divu 指令：div rs, rt */
                this.encoder.divideHiLo(this.registerOperand(operands[0], line_number),
                                        this.registerOperand(operands[1], line_number))
                return
            }
            if operands.length != 3 {
                this.fail("汇编：div/rem 需要两到三个操作数", line_number)
                return
            }
            var div_dest = this.registerOperand(operands[0], line_number)
            this.encoder.divideHiLo(this.registerOperand(operands[1], line_number),
                                    this.registerOperand(operands[2], line_number))
            if mnemonic == "div" {
                this.encoder.moveFromLo(div_dest)
            } else {
                this.encoder.moveFromHi(div_dest)
            }
            return
        }
        if mnemonic == "mult" || mnemonic == "multu" || mnemonic == "dmult" ||
           mnemonic == "dmultu" || mnemonic == "ddiv" || mnemonic == "ddivu" ||
           mnemonic == "divu" {
            if operands.length != 2 {
                this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
                return
            }
            var left = this.registerOperand(operands[0], line_number)
            var right = this.registerOperand(operands[1], line_number)
            var funct = 0x18
            if mnemonic == "multu" {
                funct = 0x19
            } else if mnemonic == "divu" {
                funct = 0x1B
            } else if mnemonic == "dmult" {
                funct = 0x1C
            } else if mnemonic == "dmultu" {
                funct = 0x1D
            } else if mnemonic == "ddiv" {
                funct = 0x1E
            } else if mnemonic == "ddivu" {
                funct = 0x1F
            }
            this.encoder.word(this.encoder.rtype(0, left, right, 0, 0, funct))
            return
        }
        if mnemonic == "ret" {
            this.encoder.jumpRegister(MipsReg.Ra)
            this.delaySlot()
            return
        }
        /* ---- 跳转与分支 ---- */
        if mnemonic == "j" || mnemonic == "b" {
            if operands.length != 1 {
                this.fail("汇编：" + mnemonic + " 需要一个标签", line_number)
                return
            }
            this.emitRelativeJump(operands[0])
            return
        }
        if mnemonic == "jal" || mnemonic == "bal" {
            if operands.length != 1 {
                this.fail("汇编：" + mnemonic + " 需要一个符号", line_number)
                return
            }
            this.image.relocations.push(new MipsRelocation(this.position(),
                                                           MipsRelocKind.MrkCall, operands[0]))
            this.encoder.jumpAndLinkIndex(0)
            this.delaySlot()
            return
        }
        if mnemonic == "jr" {
            if operands.length != 1 {
                this.fail("汇编：jr 需要一个寄存器", line_number)
                return
            }
            this.encoder.jumpRegister(this.registerOperand(operands[0], line_number))
            this.delaySlot()
            return
        }
        if mnemonic == "jalr" {
            if operands.length == 1 {
                this.encoder.jumpAndLinkRegister(MipsReg.Ra,
                                                 this.registerOperand(operands[0], line_number))
            } else if operands.length == 2 {
                this.encoder.jumpAndLinkRegister(
                    this.registerOperand(operands[0], line_number),
                    this.registerOperand(operands[1], line_number))
            } else {
                this.fail("汇编：jalr 需要一到两个寄存器", line_number)
                return
            }
            this.delaySlot()
            return
        }
        if mnemonic == "beq" || mnemonic == "bne" {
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
            var value_register = this.registerOperand(operands[0], line_number)
            var kind = "beq"
            if mnemonic == "bnez" {
                kind = "bne"
            }
            this.emitBranch(kind, value_register, MipsReg.Zero, operands[1])
            return
        }
        if mnemonic == "blez" || mnemonic == "bgtz" || mnemonic == "bltz" ||
           mnemonic == "bgez" {
            if operands.length != 2 {
                this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
                return
            }
            var subject = this.registerOperand(operands[0], line_number)
            var opcode = 0x06
            var register_field = 0
            if mnemonic == "bgtz" {
                opcode = 0x07
            } else if mnemonic == "bltz" {
                opcode = 0x01
            } else if mnemonic == "bgez" {
                opcode = 0x01
                register_field = 1
            }
            var base_word = this.encoder.itype(opcode, subject, register_field, 0)
            var position = this.position()
            this.encoder.word(base_word)
            this.delaySlot()
            this.fixups.push(new MipsAsmFixup(position, base_word, asm_trim(operands[1])))
            return
        }
        /* ---- 三寄存器算术 ---- */
        if this.emitArithmetic(mnemonic, operands, line_number) {
            return
        }
        /* ---- 移位 / 立即数 ---- */
        if this.emitImmediate(mnemonic, operands, line_number) {
            return
        }
        if this.emitShift(mnemonic, operands, line_number) {
            return
        }
        /* ---- 访存 ---- */
        if this.emitLoadStore(mnemonic, operands, line_number) {
            return
        }
        this.fail("汇编：暂不支持的指令 '" + mnemonic + "'", line_number)
    }

    /* 自动补延迟槽 nop：同时记标记，源码里紧跟的 nop 不再重复发射 */
    delaySlot() {
        this.encoder.nop()
        this.pendingDelay = true
    }

    /* b/j：翻译成相对分支 beq zero, zero, label */
    emitRelativeJump(label_text: string) {
        var base_word = this.encoder.itype(0x04, MipsReg.Zero, MipsReg.Zero, 0)
        var position = this.position()
        this.encoder.word(base_word)
        this.delaySlot()
        this.fixups.push(new MipsAsmFixup(position, base_word, asm_trim(label_text)))
    }

    emitBranch(mnemonic: string, rs: int, rt: int, label_text: string) {
        var opcode = 0x04
        if mnemonic == "bne" {
            opcode = 0x05
        }
        var base_word = this.encoder.itype(opcode, rs, rt, 0)
        var position = this.position()
        this.encoder.word(base_word)
        this.delaySlot()
        this.fixups.push(new MipsAsmFixup(position, base_word, asm_trim(label_text)))
    }

    /* 三寄存器运算：addu/daddu subu/dsubu and or xor nor slt sltu 与寄存器移位 */
    emitArithmetic(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var known = mnemonic == "addu" || mnemonic == "daddu" || mnemonic == "subu" ||
                    mnemonic == "dsubu" || mnemonic == "and" || mnemonic == "or" ||
                    mnemonic == "xor" || mnemonic == "nor" || mnemonic == "slt" ||
                    mnemonic == "sltu" || mnemonic == "sllv" || mnemonic == "srlv" ||
                    mnemonic == "srav" || mnemonic == "dsllv" || mnemonic == "dsrlv" ||
                    mnemonic == "dsrav"
        if !known {
            return false
        }
        if operands.length != 3 {
            this.fail("汇编：" + mnemonic + " 需要三个操作数", line_number)
            return true
        }
        var first = this.registerOperand(operands[0], line_number)
        var second = this.registerOperand(operands[1], line_number)
        var third = this.registerOperand(operands[2], line_number)
        if mnemonic == "addu" || mnemonic == "daddu" {
            this.encoder.addRegs(first, second, third)
            return true
        }
        if mnemonic == "subu" || mnemonic == "dsubu" {
            this.encoder.subRegs(first, second, third)
            return true
        }
        if mnemonic == "and" {
            this.encoder.andRegs(first, second, third)
            return true
        }
        if mnemonic == "or" {
            this.encoder.orRegs(first, second, third)
            return true
        }
        if mnemonic == "xor" {
            this.encoder.xorRegs(first, second, third)
            return true
        }
        if mnemonic == "nor" {
            this.encoder.norRegs(first, second, third)
            return true
        }
        if mnemonic == "slt" {
            this.encoder.sltRegs(first, second, third)
            return true
        }
        if mnemonic == "sltu" {
            this.encoder.sltuRegs(first, second, third)
            return true
        }
        if mnemonic == "sllv" {
            this.encoder.shiftLeftRegs(first, second, third)
            return true
        }
        if mnemonic == "srlv" {
            this.encoder.shiftRightRegs(first, second, third)
            return true
        }
        if mnemonic == "srav" {
            this.encoder.shiftArithmeticRegs(first, second, third)
            return true
        }
        if mnemonic == "dsllv" {
            this.encoder.word(this.encoder.rtype(0, third, second, first, 0, 0x14))
            return true
        }
        if mnemonic == "dsrlv" {
            this.encoder.word(this.encoder.rtype(0, third, second, first, 0, 0x16))
            return true
        }
        this.encoder.word(this.encoder.rtype(0, third, second, first, 0, 0x17))
        return true
    }

    /* 立即数与单寄存器指令：addiu/daddiu/addi andi ori xori slti sltiu lui mfhi mflo */
    emitImmediate(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var two_register = mnemonic == "mfhi" || mnemonic == "mflo"
        if two_register {
            if operands.length != 1 {
                this.fail("汇编：" + mnemonic + " 需要一个寄存器", line_number)
                return true
            }
            var destination = this.registerOperand(operands[0], line_number)
            if mnemonic == "mfhi" {
                this.encoder.moveFromHi(destination)
            } else {
                this.encoder.moveFromLo(destination)
            }
            return true
        }
        var known = mnemonic == "addiu" || mnemonic == "daddiu" || mnemonic == "addi" ||
                    mnemonic == "andi" || mnemonic == "ori" || mnemonic == "xori" ||
                    mnemonic == "slti" || mnemonic == "sltiu" || mnemonic == "lui"
        if !known {
            return false
        }
        if mnemonic == "lui" {
            if operands.length != 2 {
                this.fail("汇编：lui 需要两个操作数", line_number)
                return true
            }
            this.encoder.loadUpper(this.registerOperand(operands[0], line_number),
                                   this.immediateOperand(operands[1], line_number))
            return true
        }
        if operands.length != 3 {
            this.fail("汇编：" + mnemonic + " 需要三个操作数", line_number)
            return true
        }
        var target = this.registerOperand(operands[0], line_number)
        var source = this.registerOperand(operands[1], line_number)
        var immediate = this.immediateOperand(operands[2], line_number)
        if mnemonic == "addiu" || mnemonic == "daddiu" || mnemonic == "addi" {
            this.encoder.addImmediate(target, source, immediate)
            return true
        }
        if mnemonic == "andi" {
            this.encoder.andImmediate(target, source, immediate)
            return true
        }
        if mnemonic == "ori" {
            this.encoder.orImmediate(target, source, immediate)
            return true
        }
        if mnemonic == "xori" {
            this.encoder.xorImmediate(target, source, immediate)
            return true
        }
        if mnemonic == "sltiu" {
            this.encoder.sltiuImmediate(target, source, immediate)
            return true
        }
        this.encoder.word(this.encoder.itype(0x0A, source, target, immediate))
        return true
    }

    /* 立即数移位：sll/srl/sra/dsll/dsrl/dsra/dsll32/dsrl32/dsra32 */
    emitShift(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var known = mnemonic == "sll" || mnemonic == "srl" || mnemonic == "sra" ||
                    mnemonic == "dsll" || mnemonic == "dsrl" || mnemonic == "dsra" ||
                    mnemonic == "dsll32" || mnemonic == "dsrl32" || mnemonic == "dsra32"
        if !known {
            return false
        }
        if operands.length != 3 {
            this.fail("汇编：" + mnemonic + " 需要三个操作数", line_number)
            return true
        }
        var target = this.registerOperand(operands[0], line_number)
        var source = this.registerOperand(operands[1], line_number)
        var amount = this.immediateOperand(operands[2], line_number)
        if mnemonic == "sll" {
            this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x00))
            return true
        }
        if mnemonic == "srl" {
            this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x02))
            return true
        }
        if mnemonic == "sra" {
            this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x03))
            return true
        }
        if mnemonic == "dsll" {
            this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x38))
            return true
        }
        if mnemonic == "dsrl" {
            this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x3A))
            return true
        }
        if mnemonic == "dsra" {
            this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x3B))
            return true
        }
        if mnemonic == "dsll32" {
            this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x3C))
            return true
        }
        if mnemonic == "dsrl32" {
            this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x3E))
            return true
        }
        this.encoder.word(this.encoder.rtype(0, 0, source, target, amount & 31, 0x3F))
        return true
    }

    /* 访存：lw $t0, 8($sp) / sd $ra, 0($sp) */
    emitLoadStore(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var known = mnemonic == "lb" || mnemonic == "lbu" || mnemonic == "lh" ||
                    mnemonic == "lhu" || mnemonic == "lw" || mnemonic == "lwu" ||
                    mnemonic == "ld" || mnemonic == "sb" || mnemonic == "sh" ||
                    mnemonic == "sw" || mnemonic == "sd"
        if !known {
            return false
        }
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
            return true
        }
        var target = this.registerOperand(operands[0], line_number)
        var memory = asm_trim(operands[1])
        var open = memory.indexOf("(")
        var close = memory.indexOf(")")
        if open < 0 || close < 0 || close <= open {
            this.fail("汇编：内存操作数应写成 offset(reg)", line_number)
            return true
        }
        var offset_text = asm_trim(memory.substring(0, open))
        var base_text = asm_trim(memory.substring(open + 1, close - open - 1))
        var offset = 0
        if offset_text.length > 0 {
            offset = this.immediateOperand(offset_text, line_number)
        }
        var base = this.registerOperand(base_text, line_number)
        if mnemonic == "lb" {
            this.encoder.loadByte(target, base, offset)
            return true
        }
        if mnemonic == "lbu" {
            this.encoder.loadByteUnsigned(target, base, offset)
            return true
        }
        if mnemonic == "lh" {
            this.encoder.loadHalf(target, base, offset)
            return true
        }
        if mnemonic == "lhu" {
            this.encoder.loadHalfUnsigned(target, base, offset)
            return true
        }
        if mnemonic == "lw" {
            this.encoder.word(this.encoder.itype(0x23, base, target, offset))
            return true
        }
        if mnemonic == "lwu" {
            this.encoder.word(this.encoder.itype(0x27, base, target, offset))
            return true
        }
        if mnemonic == "ld" {
            this.encoder.word(this.encoder.itype(0x37, base, target, offset))
            return true
        }
        if mnemonic == "sb" {
            this.encoder.storeByte(target, base, offset)
            return true
        }
        if mnemonic == "sh" {
            this.encoder.storeHalf(target, base, offset)
            return true
        }
        if mnemonic == "sw" {
            this.encoder.word(this.encoder.itype(0x2B, base, target, offset))
            return true
        }
        this.encoder.word(this.encoder.itype(0x3F, base, target, offset))
        return true
    }
}
