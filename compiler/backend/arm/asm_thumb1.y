// ============================================================================
// compiler / backend —— thumb-1（ARMv6-M / Cortex-M0）手写汇编器
//
// 与 asm_thumb.y（Thumb-2）同一套骨架：输入 .s，输出 ELF32 可重定位目标文件，
// 机器码写进 ArmCodeGenerator（cpu=m0，编码器是 Thumb1Encoder）。
//
// 为什么单独一个文件：ARMv6-M 只实现了 16 位 Thumb 子集，asm_thumb.y 里的
// 32 位形式（movw/movt、IT 块、ldrd/strd、sdiv 等）在 Cortex-M0 上是非法
// 指令。这里只接受 16 位编码，遇到只有 32 位形式的助记符就报错，避免产出
// 在目标 CPU 上跑不起来的映像。
//
// 覆盖范围（ARMv6-M 的 16 位指令）：
//   movs/mov、adds/add、subs/sub、cmp、ands/orrs/eors/bics、mvns、tst、
//   negs/rsbs、adcs/sbcs、muls、lsls/lsrs/asrs（立即数与寄存器）、
//   ldr/str/ldrb/strb/ldrh/strh/ldrsb/ldrsh（imm5、寄存器偏移、sp 相对）、
//   push/pop、b、b<cond>、bl、bx、svc、nop。
// ============================================================================

/* 单条指令的待回填分支 */
import "backend/x86" { asm_find_colon, asm_is_number, asm_number, asm_split_operands, asm_trim, asm_word_end }
import "semantic" { SemanticContext }

export class Thumb1AsmFixup {
    var position: int = 0
    var name: string = ""
    /* 0 = b<cond>（imm8，±256）；1 = b（imm11，±2KB）；2 = bl（32 位） */
    var kind: int = 0

    init(position: int, name: string, kind: int) {
        this.position = position
        this.name = name
        this.kind = kind
    }
}

/* 寄存器名 → 编号（r0-r12 / sp / lr / pc），未知返回 -1 */
export function thumb1_register_number(name: string): int {
    var text = asm_trim(name)
    if text == "sp" {
        return 13
    }
    if text == "lr" {
        return 14
    }
    if text == "pc" {
        return 15
    }
    if text.length < 2 || text.charCodeAt(0) != 'r' {
        return -1
    }
    var digits = text.substring(1, text.length - 1)
    if !asm_is_number(digits) {
        return -1
    }
    var number = asm_number(digits)
    if number < 0 || number > 15 {
        return -1
    }
    return number
}

/* 去掉寄存器列表的花括号：{r4, lr} / r4,lr 两种写法都接受 */
export function thumb1_strip_braces(rest: string): string {
    var text = asm_trim(rest)
    if text.length >= 2 && text.charCodeAt(0) == '{' {
        text = asm_trim(text.substring(1, text.length - 2))
    }
    return text
}

/* 立即数在 ARM 汇编里习惯写成 #imm，解析前先去掉前缀的井号 */
export function thumb1_strip_hash(text: string): string {
    var trimmed = asm_trim(text)
    if trimmed.length > 0 && trimmed.charCodeAt(0) == '#' {
        return asm_trim(trimmed.substring(1, trimmed.length - 1))
    }
    return trimmed
}

export function thumb1_is_number(text: string): bool {
    return asm_is_number(thumb1_strip_hash(text))
}

export function thumb1_number(text: string): int {
    return asm_number(thumb1_strip_hash(text))
}

export class Thumb1AsmAssembler {
    var context: SemanticContext
    var sourcePath: string
    var text: string
    var image: ArmCodeGenerator
    var errors: int = 0
    var currentSection: int = 0
    var symbolSections: Map<string, int> = new Map<string, int>()
    var fixups: Vector<Thumb1AsmFixup>

    init(context: SemanticContext, source_path: string, text: string,
         image: ArmCodeGenerator) {
        this.context = context
        this.sourcePath = source_path
        this.text = text
        this.image = image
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

    /* 数据字节按当前段写进 .text 或 .rodata */
    emitDataByte(value: int) {
        if this.currentSection == 0 {
            this.image.text.emitByte(value & 0xFF)
            return
        }
        this.image.rodata.emitByte(value & 0xFF)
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

    /* 回填 16 位分支；bl 用父类的 32 位 Thumb 回填（位序分散且 J1/J2 取反） */
    resolveFixups() {
        var index = 0
        while index < this.fixups.length {
            var item = this.fixups[index]
            var target = this.image.text.labelOffset(item.name)
            if target < 0 {
                this.fail("汇编：未定义的分支标签 '" + item.name + "'", 0)
                index += 1
                continue
            }
            var offset = target - (item.position + 4)
            var word = this.image.text.buffer.getUint32(item.position)
            if item.kind == 2 {
                thumb_patch_branch32(this.image.text.buffer, item.position, offset - 4)
                index += 1
                continue
            }
            if item.kind == 1 {
                if offset < -2048 || offset > 2046 || offset % 2 != 0 {
                    this.fail("汇编：b 的目标超出 ±2KB 范围 '" + item.name + "'", 0)
                }
                var imm11 = (offset >> 1) & 0x7FF
                this.image.text.buffer.setUint32(item.position,
                                                 (word & 0xFFFFF800) | 0xE000 | imm11)
                index += 1
                continue
            }
            if offset < -256 || offset > 254 || offset % 2 != 0 {
                this.fail("汇编：b<cond> 的目标超出 ±256 字节范围 '" + item.name + "'", 0)
            }
            var half = word & 0xFFFF
            this.image.text.buffer.setUint32(item.position,
                                             (word & 0xFFFF0000) |
                                             ((half & 0xFF00) | ((offset >> 1) & 0xFF)))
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
           name == ".fpu" || name == ".eabi_attribute" || name == ".code" {
            return
        }
        if name == ".byte" {
            this.emitDataValues(rest, 1, line_number)
            return
        }
        if name == ".hword" || name == ".short" || name == ".word" || name == ".long" {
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
        if name == ".align" || name == ".p2align" {
            if asm_is_number(rest) {
                var alignment = asm_number(rest)
                while alignment > 1 && this.position() % alignment != 0 {
                    this.emitDataByte(0)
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

    /* ------------------------------------------------------------ 指令分发 */

    /* 例外条件码：eq ne cs cc mi pl vs vc hi ls ge lt gt le */
    conditionCode(mnemonic: string): int {
        if mnemonic.length < 3 || mnemonic.charCodeAt(0) != 'b' {
            return -1
        }
        var suffix = mnemonic.substring(1, mnemonic.length - 1)
        if suffix == "eq" {
            return 0
        }
        if suffix == "ne" {
            return 1
        }
        if suffix == "cs" || suffix == "hs" {
            return 2
        }
        if suffix == "cc" || suffix == "lo" {
            return 3
        }
        if suffix == "mi" {
            return 4
        }
        if suffix == "pl" {
            return 5
        }
        if suffix == "vs" {
            return 6
        }
        if suffix == "vc" {
            return 7
        }
        if suffix == "hi" {
            return 8
        }
        if suffix == "ls" {
            return 9
        }
        if suffix == "ge" {
            return 10
        }
        if suffix == "lt" {
            return 11
        }
        if suffix == "gt" {
            return 12
        }
        if suffix == "le" {
            return 13
        }
        return -1
    }

    instruction(line: string, line_number: int) {
        var end = asm_word_end(line)
        var mnemonic = line
        var rest = ""
        if end >= 0 {
            mnemonic = line.substring(0, end)
            rest = asm_trim(line.substring(end + 1, line.length - end - 1))
        }
        if this.currentSection != 0 {
            this.fail("汇编：指令只能出现在 .text 段", line_number)
            return
        }
        var operands = asm_split_operands(rest)
        if mnemonic == "nop" {
            this.emitHalf(0xBF00)
            return
        }
        if mnemonic == "svc" {
            if operands.length != 1 || !thumb1_is_number(operands[0]) {
                this.fail("汇编：svc 需要一个立即数", line_number)
                return
            }
            this.emitHalf(0xDF00 | (thumb1_number(operands[0]) & 0xFF))
            return
        }
        if mnemonic == "emms" {
            this.fail("汇编：ARMv6-M（m0）没有 emms", line_number)
            return
        }
        if mnemonic == "bx" {
            if operands.length != 1 {
                this.fail("汇编：bx 需要一个寄存器", line_number)
                return
            }
            var bx_register = thumb1_register_number(operands[0])
            if bx_register < 0 {
                this.fail("汇编：bx 的操作数必须是寄存器", line_number)
                return
            }
            this.emitHalf(0x4700 | ((bx_register & 15) << 3))
            return
        }
        if mnemonic == "b" {
            if operands.length != 1 {
                this.fail("汇编：b 需要一个标签", line_number)
                return
            }
            this.fixups.push(new Thumb1AsmFixup(this.position(), operands[0], 1))
            this.emitHalf(0xE000)
            return
        }
        var condition = this.conditionCode(mnemonic)
        if condition >= 0 {
            if operands.length != 1 {
                this.fail("汇编：" + mnemonic + " 需要一个标签", line_number)
                return
            }
            this.fixups.push(new Thumb1AsmFixup(this.position(), operands[0], 0))
            this.emitHalf(0xD000 | (condition << 8))
            return
        }
        if mnemonic == "bl" {
            if operands.length != 1 {
                this.fail("汇编：bl 需要一个标签", line_number)
                return
            }
            this.fixups.push(new Thumb1AsmFixup(this.position(), operands[0], 2))
            this.image.text.emitInt32(0xDFFFF7FF)
            return
        }
        if mnemonic == "push" || mnemonic == "pop" {
            this.emitPushPop(mnemonic, rest, line_number)
            return
        }
        if this.emitDataProcessing(mnemonic, operands, line_number) {
            return
        }
        if this.emitLoadStore(mnemonic, operands, line_number) {
            return
        }
        this.fail("汇编：ARMv6-M（m0）不支持指令 '" + mnemonic +
                  "'（Thumb-1 只有 16 位编码）", line_number)
    }

    /* push {…} / pop {…}：只能压 r0-r7、lr / pc */
    emitPushPop(mnemonic: string, rest: string, line_number: int) {
        var list_text = thumb1_strip_braces(rest)
        var items = asm_split_operands(list_text)
        var list = 0
        var special = 0
        for item in items {
            var register = thumb1_register_number(item)
            if register < 0 {
                this.fail("汇编：" + mnemonic + " 的寄存器列表无法解析 '" + item + "'",
                          line_number)
                return
            }
            if register < 8 {
                list = list | (1 << register)
            } else if mnemonic == "push" && register == 14 {
                special = 0x100
            } else if mnemonic == "pop" && register == 15 {
                special = 0x100
            } else {
                this.fail("汇编：" + mnemonic + " 只能使用 r0-r7（以及 " +
                          "push 的 lr / pop 的 pc）", line_number)
                return
            }
        }
        if list == 0 && special == 0 {
            this.fail("汇编：" + mnemonic + " 的寄存器列表为空", line_number)
            return
        }
        if mnemonic == "push" {
            this.emitHalf(0xB400 | special | list)
            return
        }
        this.emitHalf(0xBC00 | special | list)
    }

    /* movs/adds/subs/cmp/ands/orrs/eors/bics/mvns/tst/negs/rsbs/adcs/sbcs/muls/lsls/lsrs/asrs */
    emitDataProcessing(mnemonic: string, operands: Vector<string>,
                       line_number: int): bool {
        var base_name = mnemonic
        var set_flags = false
        if base_name == "adc" || base_name == "adcs" || base_name == "sbc" ||
           base_name == "sbcs" || base_name == "neg" || base_name == "negs" ||
           base_name == "rsb" || base_name == "rsbs" || base_name == "mul" ||
           base_name == "muls" {
            set_flags = true
        }
        /* 统一去掉末尾的 s（adds → add 等） */
        var length = base_name.length
        if length > 1 && base_name.charCodeAt(length - 1) == 's' {
            var trimmed = base_name.substring(0, length - 1)
            if trimmed == "mov" || trimmed == "add" || trimmed == "sub" ||
               trimmed == "cmp" || trimmed == "and" || trimmed == "orr" ||
               trimmed == "eor" || trimmed == "bic" || trimmed == "mvn" ||
               trimmed == "tst" || trimmed == "lsl" || trimmed == "lsr" ||
               trimmed == "asr" {
                base_name = trimmed
                set_flags = true
            }
        }
        if base_name == "adc" || base_name == "adcs" {
            base_name = "adc"
            set_flags = true
        }
        if base_name == "sbc" || base_name == "sbcs" {
            base_name = "sbc"
            set_flags = true
        }
        if base_name == "neg" || base_name == "negs" || base_name == "rsb" ||
           base_name == "rsbs" {
            base_name = "rsb"
            set_flags = true
        }
        if base_name == "mul" || base_name == "muls" {
            base_name = "mul"
            set_flags = true
        }
        var known = base_name == "mov" || base_name == "add" || base_name == "sub" ||
                    base_name == "cmp" || base_name == "and" || base_name == "orr" ||
                    base_name == "eor" || base_name == "bic" || base_name == "mvn" ||
                    base_name == "tst" || base_name == "lsl" || base_name == "lsr" ||
                    base_name == "asr" || base_name == "adc" || base_name == "sbc" ||
                    base_name == "rsb" || base_name == "mul"
        if !known {
            return false
        }
        if operands.length < 2 {
            this.fail("汇编：" + mnemonic + " 需要至少两个操作数", line_number)
            return true
        }
        var destination = thumb1_register_number(operands[0])
        if destination < 0 {
            this.fail("汇编：" + mnemonic + " 的目标必须是寄存器", line_number)
            return true
        }
        this.emitDataProcessingForm(base_name, destination, operands, line_number)
        return true
    }

    emitDataProcessingForm(base_name: string, destination: int,
                           operands: Vector<string>, line_number: int) {
        var second = operands[1]
        var source = thumb1_register_number(second)
        var is_immediate = thumb1_is_number(second)
        if base_name == "mov" {
            if is_immediate {
                var value = thumb1_number(second)
                if destination < 8 && value >= 0 && value <= 255 {
                    this.emitHalf(0x2000 | ((destination & 7) << 8) | value)
                    return
                }
                this.fail("汇编：movs 的立即数必须落在 0..255", line_number)
                return
            }
            if source < 0 {
                this.fail("汇编：mov 的源操作数无法解析", line_number)
                return
            }
            if destination < 8 && source < 8 {
                this.emitHalf(0x0000 | ((source & 7) << 3) | (destination & 7))
                return
            }
            this.emitHalf(0x4600 | ((destination & 8) << 4) | ((source & 15) << 3) |
                          (destination & 7))
            return
        }
        if base_name == "add" || base_name == "sub" {
            this.emitAddSub(base_name, destination, operands, line_number)
            return
        }
        if base_name == "cmp" {
            if is_immediate {
                var value2 = thumb1_number(second)
                if destination < 8 && value2 >= 0 && value2 <= 255 {
                    this.emitHalf(0x2800 | ((destination & 7) << 8) | value2)
                    return
                }
                this.fail("汇编：cmp 的立即数必须落在 0..255", line_number)
                return
            }
            if source < 0 {
                this.fail("汇编：cmp 的源操作数无法解析", line_number)
                return
            }
            if destination < 8 && source < 8 {
                this.emitHalf(0x4280 | ((source & 7) << 3) | (destination & 7))
                return
            }
            this.emitHalf(0x4500 | ((destination & 8) << 4) | ((source & 15) << 3) |
                          (destination & 7))
            return
        }
        if base_name == "lsl" || base_name == "lsr" || base_name == "asr" {
            this.emitShiftForm(base_name, destination, operands, line_number)
            return
        }
        /* and/orr/eor/bic/mvn/tst/adc/sbc/rsb/mul：三操作数编码的 3 位寄存器形式 */
        var opcode = 0x4000
        if base_name == "eor" {
            opcode = 0x4040
        } else if base_name == "adc" {
            opcode = 0x4140
        } else if base_name == "sbc" {
            opcode = 0x4180
        } else if base_name == "tst" {
            opcode = 0x4200
        } else if base_name == "rsb" {
            opcode = 0x4240
        } else if base_name == "cmp-unused" {
            opcode = 0x4280
        } else if base_name == "orr" {
            opcode = 0x4300
        } else if base_name == "mul" {
            opcode = 0x4340
        } else if base_name == "bic" {
            opcode = 0x4380
        } else if base_name == "mvn" {
            opcode = 0x43C0
        }
        if source < 0 || destination >= 8 || source >= 8 {
            this.fail("汇编：" + base_name + " 只支持 r0-r7", line_number)
            return
        }
        this.emitHalf(opcode | ((source & 7) << 3) | (destination & 7))
    }

    /* adds/subs：立即数、两个寄存器、以及 add sp / add rd, sp 的特殊形式 */
    emitAddSub(base_name: string, destination: int, operands: Vector<string>,
               line_number: int) {
        var immediate_base = 0x3000
        var register_base = 0x1800
        if base_name == "sub" {
            immediate_base = 0x3800
            register_base = 0x1A00
        }
        /* add sp, #imm8*4 / sub sp, #imm8*4 */
        if destination == 13 {
            if operands.length != 2 || !thumb1_is_number(operands[1]) {
                this.fail("汇编：" + base_name + " sp 需要一个立即数", line_number)
                return
            }
            var amount = thumb1_number(operands[1])
            if amount < 0 {
                /* add sp, #-N 等价于 sub sp, #N */
                if base_name == "add" {
                    base_name = "sub"
                } else {
                    base_name = "add"
                }
                amount = 0 - amount
            }
            if amount > 508 || amount % 4 != 0 {
                this.fail("汇编：" + base_name + " sp 的立即数必须是 4 的倍数且 ≤ 508",
                          line_number)
                return
            }
            var encoded = amount / 4
            if base_name == "add" {
                this.emitHalf(0xB000 | encoded)
            } else {
                this.emitHalf(0xB080 | encoded)
            }
            return
        }
        if destination >= 8 {
            this.fail("汇编：" + base_name + " 的目标必须是 r0-r7（或 sp）", line_number)
            return
        }
        var second = operands[1]
        var source = thumb1_register_number(second)
        var is_immediate = thumb1_is_number(second)
        if operands.length == 2 && is_immediate {
            var value = thumb1_number(second)
            if value < 0 || value > 255 {
                this.fail("汇编：" + base_name + " 的立即数必须落在 0..255", line_number)
                return
            }
            this.emitHalf(immediate_base | ((destination & 7) << 8) | value)
            return
        }
        /* add rd, sp, #imm8*4 */
        if operands.length == 3 && source == 13 && thumb1_is_number(operands[2]) {
            var offset = thumb1_number(operands[2])
            if offset < 0 || offset > 1020 || offset % 4 != 0 {
                this.fail("汇编：" + base_name + " rd, sp 的立即数必须是 4 的倍数且 ≤ 1020",
                          line_number)
                return
            }
            this.emitHalf(0xA800 | ((destination & 7) << 8) | (offset / 4))
            return
        }
        /* add rd, rn, #imm3 */
        if operands.length == 3 && source >= 0 && thumb1_is_number(operands[2]) {
            var value3 = thumb1_number(operands[2])
            if source >= 8 || value3 < 0 || value3 > 7 {
                this.fail("汇编：" + base_name + " rd, rn, #imm 只支持 r0-r7 与 0..7",
                          line_number)
                return
            }
            var imm_base = 0x1C00
            if base_name == "sub" {
                imm_base = 0x1E00
            }
            this.emitHalf(imm_base | ((value3 & 7) << 6) | ((source & 7) << 3) |
                          (destination & 7))
            return
        }
        /* add rd, rn, rm */
        if operands.length == 3 {
            var third = thumb1_register_number(operands[2])
            if source < 8 && third >= 0 && third < 8 {
                this.emitHalf(register_base | ((third & 7) << 6) | ((source & 7) << 3) |
                              (destination & 7))
                return
            }
            /* 高寄存器形式（两操作数）：add rd, rm */
            if source >= 0 && base_name == "add" && operands.length == 2 {
                this.emitHalf(0x4400 | ((destination & 8) << 4) | ((source & 15) << 3) |
                              (destination & 7))
                return
            }
            this.fail("汇编：" + base_name + " 的操作数组合不支持", line_number)
            return
        }
        /* add rd, rm（高寄存器） */
        if source >= 0 && base_name == "add" {
            this.emitHalf(0x4400 | ((destination & 8) << 4) | ((source & 15) << 3) |
                          (destination & 7))
            return
        }
        this.fail("汇编：" + base_name + " 的操作数无法解析", line_number)
    }

    /* lsls/lsrs/asrs：立即数形式与寄存器形式 */
    emitShiftForm(base_name: string, destination: int, operands: Vector<string>,
                  line_number: int) {
        var opcode = 0x0000
        if base_name == "lsr" {
            opcode = 0x0800
        } else if base_name == "asr" {
            opcode = 0x1000
        }
        var register_base = 0x4080
        if base_name == "lsr" {
            register_base = 0x40C0
        } else if base_name == "asr" {
            register_base = 0x4100
        }
        if destination >= 8 {
            this.fail("汇编：" + base_name + " 的目标必须是 r0-r7", line_number)
            return
        }
        if operands.length == 3 && thumb1_is_number(operands[2]) {
            var source = thumb1_register_number(operands[1])
            var amount = thumb1_number(operands[2])
            if source < 0 || source >= 8 || amount < 0 || amount > 31 {
                this.fail("汇编：" + base_name + " rd, rm, #imm 只支持 r0-r7 与 0..31",
                          line_number)
                return
            }
            this.emitHalf(opcode | ((amount & 31) << 6) | ((source & 7) << 3) |
                          (destination & 7))
            return
        }
        if operands.length == 2 {
            var source2 = thumb1_register_number(operands[1])
            if source2 < 0 || source2 >= 8 {
                this.fail("汇编：" + base_name + " 只支持 r0-r7", line_number)
                return
            }
            this.emitHalf(register_base | ((source2 & 7) << 3) | (destination & 7))
            return
        }
        this.fail("汇编：" + base_name + " 的操作数无法解析", line_number)
    }

    /* ldr/str/ldrb/strb/ldrh/strh/ldrsb/ldrsh */
    emitLoadStore(mnemonic: string, operands: Vector<string>,
                  line_number: int): bool {
        var known = mnemonic == "ldr" || mnemonic == "str" || mnemonic == "ldrb" ||
                    mnemonic == "strb" || mnemonic == "ldrh" || mnemonic == "strh" ||
                    mnemonic == "ldrsb" || mnemonic == "ldrsh"
        if !known {
            return false
        }
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
            return true
        }
        var target = thumb1_register_number(operands[0])
        if target < 0 || target >= 8 {
            this.fail("汇编：" + mnemonic + " 的目标必须是 r0-r7", line_number)
            return true
        }
        var memory = operands[1]
        var inner = asm_trim(memory)
        if inner.length < 2 || inner.charCodeAt(0) != '[' {
            this.fail("汇编：" + mnemonic + " 的第二个操作数必须是内存引用", line_number)
            return true
        }
        inner = asm_trim(inner.substring(1, inner.length - 2))
        var parts = asm_split_operands(inner)
        if parts.length == 0 {
            this.fail("汇编：内存操作数为空", line_number)
            return true
        }
        var base_register = thumb1_register_number(parts[0])
        if base_register < 0 {
            this.fail("汇编：内存操作数的基址必须是寄存器", line_number)
            return true
        }
        /* ldr rd, [sp, #imm8*4] / str rd, [sp, #imm8*4] */
        if base_register == 13 {
            if parts.length != 2 || !thumb1_is_number(parts[1]) ||
               (mnemonic != "ldr" && mnemonic != "str") {
                this.fail("汇编：sp 相对寻址只支持 ldr/str 与立即数偏移", line_number)
                return true
            }
            var offset = thumb1_number(parts[1])
            if offset < 0 || offset > 1020 || offset % 4 != 0 {
                this.fail("汇编：sp 相对偏移必须是 4 的倍数且 ≤ 1020", line_number)
                return true
            }
            var sp_base = 0x9800
            if mnemonic == "str" {
                sp_base = 0x9000
            }
            this.emitHalf(sp_base | ((target & 7) << 8) | (offset / 4))
            return true
        }
        if parts.length == 2 && !thumb1_is_number(parts[1]) {
            var index_register = thumb1_register_number(parts[1])
            if index_register < 0 || index_register >= 8 || base_register >= 8 {
                this.fail("汇编：寄存器偏移寻址只支持 r0-r7", line_number)
                return true
            }
            var register_base = 0x5800
            if mnemonic == "str" {
                register_base = 0x5000
            } else if mnemonic == "ldrb" {
                register_base = 0x5C00
            } else if mnemonic == "strb" {
                register_base = 0x5400
            } else if mnemonic == "ldrh" {
                register_base = 0x5A00
            } else if mnemonic == "strh" {
                register_base = 0x5200
            } else if mnemonic == "ldrsb" {
                register_base = 0x5E00
            } else if mnemonic == "ldrsh" {
                register_base = 0x5E00
            }
            this.emitHalf(register_base | ((index_register & 7) << 6) |
                          ((base_register & 7) << 3) | (target & 7))
            return true
        }
        var byte_offset = 0
        if parts.length == 2 {
            if !thumb1_is_number(parts[1]) {
                this.fail("汇编：内存偏移无法解析", line_number)
                return true
            }
            byte_offset = thumb1_number(parts[1])
        }
        if base_register >= 8 {
            this.fail("汇编：立即数偏移寻址的基址必须是 r0-r7", line_number)
            return true
        }
        var imm_base = 0x6800
        var scale = 4
        if mnemonic == "str" {
            imm_base = 0x6000
        } else if mnemonic == "ldrb" {
            imm_base = 0x7800
            scale = 1
        } else if mnemonic == "strb" {
            imm_base = 0x7000
            scale = 1
        } else if mnemonic == "ldrh" {
            imm_base = 0x8800
            scale = 2
        } else if mnemonic == "strh" {
            imm_base = 0x8000
            scale = 2
        } else if mnemonic == "ldrsb" || mnemonic == "ldrsh" {
            this.fail("汇编：ldrsb/ldrsh 只有寄存器偏移形式", line_number)
            return true
        }
        if byte_offset < 0 || byte_offset % scale != 0 || byte_offset / scale > 31 {
            this.fail("汇编：立即数偏移超范围（要求 " + (string)scale +
                      " 字节对齐且不超过 " + (string)(31 * scale) + "）", line_number)
            return true
        }
        var encoded = byte_offset / scale
        this.emitHalf(imm_base | ((encoded & 31) << 6) | ((base_register & 7) << 3) |
                      (target & 7))
        return true
    }
}
