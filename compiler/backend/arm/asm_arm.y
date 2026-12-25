// ============================================================================
// compiler / backend —— ARM（A32）手写汇编器
//
// 与 x64 的 asm_assembler.y 分工一致：输入 .s，输出 ELF32 可重定位目标文件。
// 机器码写进一个 ArmCodeGenerator（当作"代码镜像"容器），复用它的
// .text/.rodata 缓冲、符号表与 ArmElfWriter，因此汇编产物与编译器生成的
// .o 完全同构，可以一起交给链接器。
//
// 覆盖范围（A32 基础整数指令集全量）：
//   * 数据处理 16 条（and eor sub rsb add adc sbc rsc tst teq cmp cmn orr mov
//     bic mvn），支持条件码、S 后缀、立即数 / 寄存器 / 移位寄存器三种操作数；
//   * 传送 movw / movt（ARMv6T2+，汇编器不限制目标 cpu，交硬件判定）；
//   * 乘法族 mul mla umull umlal smull smlal；
//   * 单寄存器访存 ldr str ldrb strb（模式 2 全部寻址：
//     [Rn] / [Rn,#±imm] / [Rn,#±imm]! / [Rn],#±imm / [Rn,±Rm,shift] ...）；
//   * 半字与有符号访存 ldrh strh ldrsb ldrsh ldrd strd（模式 3）；
//   * 多寄存器访存 ldm/stm 的 ia ib da db 四种模式（含 ! 与 ^），
//     以及 push/pop 别名；
//   * swp swpb / mrs msr / bx blx / clz / qadd qsub qdadd qdsub /
//     smulbb smulbt smultb smultt / smlabb smlabt smlatb smlatt / sdiv udiv；
//   * 分支 b bl（条件分支、外部符号走 R_ARM_CALL）、adr、swi/svc、bkpt、nop。
//
// 伪指令：
//   * ldr Rd, =expr：expr 是常数或符号，常量化成文字池（.text 末尾统一发出），
//     符号在池子里登记 R_ARM_ABS32；
//   * .text / .rodata / .data / .section <名> / .globl / .extern / .byte /
//     .half / .word / .ascii / .asciz / .string / .zero / .align / .p2align。
//
// 注意：.data 段在 ARM 目标里暂时并入 .rodata（arm 后端不支持可写全局）。
// ============================================================================

/* 助记符解析结果：基名 + 条件码 + S 后缀 */
import "backend/x86" { asm_find_colon, asm_is_number, asm_number, asm_split_operands, asm_trim, asm_word_end }
import "semantic" { SemanticContext }

export class A32Mnemonic {
    var base: string = ""
    var cond: int = 14
    var setFlags: bool = false
    var valid: bool = false
}

/* 操作数 2（数据处理指令的第二个源操作数） */
export class A32Operand2 {
    var isValid: bool = false
    var isImmediate: bool = false
    var immediate: int = 0
    var reg: int = 0
    /* 0=lsl 1=lsr 2=asr 3=ror 4=rrx */
    var shiftType: int = 0
    var shiftImm: int = 0
    /* >=0 表示移位量来自寄存器（Rm, lsl Rs） */
    var shiftReg: int = -1
    var symbol: string = ""
}

/* 访存地址（模式 2 / 模式 3 通用描述） */
export class A32Address {
    var valid: bool = false
    var base: int = 0
    var offsetIsRegister: bool = false
    var offset: int = 0
    var offsetReg: int = -1
    var shiftType: int = 0
    var shiftImm: int = 0
    var add: bool = true
    var preIndexed: bool = true
    var writeBack: bool = false
    var symbol: string = ""
}

/* ARM 寄存器名 → 编号；未知返回 -1 */
export function a32_register(text: string): int {
    var name = asm_trim(text)
    if name.length == 0 {
        return -1
    }
    if name == "sp" {
        return 13
    }
    if name == "lr" {
        return 14
    }
    if name == "pc" {
        return 15
    }
    if name == "fp" {
        return 11
    }
    if name == "ip" {
        return 12
    }
    if name == "sb" {
        return 9
    }
    if name == "sl" {
        return 10
    }
    if name.charCodeAt(0) != 'r' {
        return -1
    }
    var digits = name.substring(1, name.length - 1)
    if digits.length == 0 || !asm_is_number(digits) {
        return -1
    }
    var number = asm_number(digits)
    if number < 0 || number > 15 {
        return -1
    }
    return number
}

/* 条件码名 → 编码；未知返回 -1 */
export function a32_condition(text: string): int {
    if text == "eq" {
        return 0
    }
    if text == "ne" {
        return 1
    }
    if text == "cs" || text == "hs" {
        return 2
    }
    if text == "cc" || text == "lo" {
        return 3
    }
    if text == "mi" {
        return 4
    }
    if text == "pl" {
        return 5
    }
    if text == "vs" {
        return 6
    }
    if text == "vc" {
        return 7
    }
    if text == "hi" {
        return 8
    }
    if text == "ls" {
        return 9
    }
    if text == "ge" {
        return 10
    }
    if text == "lt" {
        return 11
    }
    if text == "gt" {
        return 12
    }
    if text == "le" {
        return 13
    }
    if text == "al" {
        return 14
    }
    return -1
}

/* 基名表（按长度从长到短，保证 movw 先于 mov 匹配） */
export function a32_mnemonic_names(): Vector<string> {
    var names: Vector<string> = []
    names.push("lsl")
    names.push("lsr")
    names.push("asr")
    names.push("ror")
    names.push("sxtb16")
    names.push("uxtb16")
    names.push("itttt")
    names.push("itet")
    names.push("itee")
    names.push("ittt")
    names.push("revsh")
    names.push("rev16")
    names.push("cbnz")
    names.push("cbz")
    names.push("ite")
    names.push("itt")
    names.push("mls")
    names.push("rev")
    names.push("sxtb")
    names.push("sxth")
    names.push("uxtb")
    names.push("uxth")
    names.push("it")
    names.push("smlabb")
    names.push("smlabt")
    names.push("smlatb")
    names.push("smlatt")
    names.push("smulbb")
    names.push("smulbt")
    names.push("smultb")
    names.push("smultt")
    names.push("ldmia")
    names.push("ldmib")
    names.push("ldmda")
    names.push("ldmdb")
    names.push("stmia")
    names.push("stmib")
    names.push("stmda")
    names.push("stmdb")
    names.push("ldmfd")
    names.push("ldmfa")
    names.push("ldmed")
    names.push("ldmea")
    names.push("stmfd")
    names.push("stmfa")
    names.push("stmed")
    names.push("stmea")
    names.push("ldrsb")
    names.push("ldrsh")
    names.push("movw")
    names.push("movt")
    names.push("qadd")
    names.push("qsub")
    names.push("qdadd")
    names.push("qdsub")
    names.push("umull")
    names.push("umlal")
    names.push("smull")
    names.push("smlal")
    names.push("sdiv")
    names.push("udiv")
    names.push("swpb")
    names.push("ldrd")
    names.push("strd")
    names.push("ldrh")
    names.push("strh")
    names.push("ldrb")
    names.push("strb")
    names.push("push")
    names.push("pop")
    names.push("and")
    names.push("eor")
    names.push("sub")
    names.push("rsb")
    names.push("add")
    names.push("adc")
    names.push("sbc")
    names.push("rsc")
    names.push("tst")
    names.push("teq")
    names.push("cmp")
    names.push("cmn")
    names.push("orr")
    names.push("mov")
    names.push("bic")
    names.push("mvn")
    names.push("mul")
    names.push("mla")
    names.push("ldr")
    names.push("str")
    names.push("ldm")
    names.push("stm")
    names.push("swp")
    names.push("mrs")
    names.push("msr")
    names.push("blx")
    names.push("bl")
    names.push("bx")
    names.push("swi")
    names.push("svc")
    names.push("bkpt")
    names.push("clz")
    names.push("adr")
    names.push("nop")
    names.push("b")
    return names
}

/* 解析助记符：基名 + 条件码 + S 后缀 */
export function a32_parse_mnemonic(text: string): A32Mnemonic {
    var info = new A32Mnemonic()
    var name = text
    var names = a32_mnemonic_names()
    for candidate in names {
        if name.length < candidate.length {
            continue
        }
        if name.substring(0, candidate.length) != candidate {
            continue
        }
        var rest = name.substring(candidate.length, name.length - candidate.length)
        var condition = 14
        var flags = false
        if rest.length > 1 && rest.charCodeAt(0) == 's' {
            /* 先试 "s + 条件码"（addsne） */
            var code = a32_condition(rest.substring(1, rest.length - 1))
            if code >= 0 {
                flags = true
                condition = code
                rest = ""
            }
        }
        if rest.length > 0 {
            if rest == "s" {
                flags = true
                rest = ""
            } else {
                var code2 = a32_condition(rest)
                if code2 < 0 {
                    continue
                }
                condition = code2
                rest = ""
            }
        }
        if rest.length > 0 {
            continue
        }
        info.base = candidate
        info.cond = condition
        info.setFlags = flags
        info.valid = true
        return info
    }
    return info
}

/* 数据处理指令的操作码；不是数据处理指令返回 -1 */
export function a32_data_opcode(base: string): int {
    if base == "and" {
        return 0
    }
    if base == "eor" {
        return 1
    }
    if base == "sub" {
        return 2
    }
    if base == "rsb" {
        return 3
    }
    if base == "add" {
        return 4
    }
    if base == "adc" {
        return 5
    }
    if base == "sbc" {
        return 6
    }
    if base == "rsc" {
        return 7
    }
    if base == "tst" {
        return 8
    }
    if base == "teq" {
        return 9
    }
    if base == "cmp" {
        return 10
    }
    if base == "cmn" {
        return 11
    }
    if base == "orr" {
        return 12
    }
    if base == "mov" {
        return 13
    }
    if base == "bic" {
        return 14
    }
    if base == "mvn" {
        return 15
    }
    return -1
}

/* 8 位立即数 + 偶数位移的编码；不可编码返回 -1。
 * 还原关系是 imm32 = imm8 ROR (2*rotation)，所以反解要先左旋等价量。 */
export function a32_encode_immediate(value: int): int {
    var raw = value & 0xFFFFFFFF
    var rotation = 0
    while rotation < 16 {
        var candidate = arm_rotate_right_32(raw, (32 - rotation * 2) & 31)
        if candidate <= 255 {
            return (rotation << 8) | candidate
        }
        rotation += 1
    }
    return -1
}

/* 移位后缀 → (类型, 立即数)；解析失败返回 false */
export function a32_parse_shift(text: string, result: A32Operand2): bool {
    var name = asm_trim(text)
    if name.length == 0 {
        result.shiftType = 0
        result.shiftImm = 0
        return true
    }
    if name == "rrx" {
        result.shiftType = 3
        result.shiftImm = 0
        return true
    }
    var space = asm_word_end(name)
    if space < 0 {
        return false
    }
    var kind = name.substring(0, space)
    var amount = asm_trim(name.substring(space + 1, name.length - space - 1))
    if kind == "lsl" {
        result.shiftType = 0
    } else if kind == "lsr" {
        result.shiftType = 1
    } else if kind == "asr" {
        result.shiftType = 2
    } else if kind == "ror" {
        result.shiftType = 3
    } else {
        return false
    }
    if amount.length > 0 && amount.charCodeAt(0) == '#' {
        amount = asm_trim(amount.substring(1, amount.length - 1))
        if !asm_is_number(amount) {
            return false
        }
        result.shiftImm = asm_number(amount)
        return true
    }
    var shift_register = a32_register(amount)
    if shift_register < 0 {
        return false
    }
    result.shiftReg = shift_register
    return true
}

/* 解析操作数 2（可能带 #、移位后缀） */
export function a32_parse_operand2(text: string): A32Operand2 {
    var result = new A32Operand2()
    var parts = asm_split_operands(text)
    if parts.length == 0 {
        return result
    }
    var first = parts[0]
    if first.length > 0 && first.charCodeAt(0) == '#' {
        var literal = asm_trim(first.substring(1, first.length - 1))
        if !asm_is_number(literal) {
            return result
        }
        result.isImmediate = true
        result.immediate = asm_number(literal)
        result.isValid = true
        return result
    }
    var register = a32_register(first)
    if register < 0 {
        /* 单个符号：交给文字池（ldr Rd, =sym 的语法糖） */
        result.symbol = first
        return result
    }
    result.reg = register
    if parts.length > 1 {
        var shift_text = parts[1]
        if parts.length > 2 {
            shift_text = parts[1] + " " + parts[2]
        }
        if !a32_parse_shift(shift_text, result) {
            return result
        }
    }
    result.isValid = true
    return result
}

/* 操作数 2 → 12 位编码；失败返回 -1 */
export function a32_encode_operand2(op: A32Operand2): int {
    if op.isImmediate {
        return a32_encode_immediate(op.immediate)
    }
    var shift = 0
    if op.shiftReg >= 0 {
        shift = 0x10 | ((op.shiftReg & 15) << 8) | (op.shiftType << 5)
    } else {
        /* rrx 正好是"类型 11 + 移位量 0"，与通用形式一致 */
        shift = ((op.shiftImm & 31) << 7) | (op.shiftType << 5)
    }
    return shift | (op.reg & 15)
}

/* 寄存器列表（"r0-r3, lr"）→ 位掩码；失败返回 -1 */
export function a32_register_list(list: string): int {
    var mask = 0
    var text = asm_trim(list)
    var inside = text
    if text.length >= 2 {
        if text.charCodeAt(0) == '{' && text.charCodeAt(text.length - 1) == '}' {
            inside = text.substring(1, text.length - 2)
        }
    }
    var parts = asm_split_operands(inside)
    for part in parts {
        var token = asm_trim(part)
        if token.length == 0 {
            continue
        }
        var dash = token.indexOf("-")
        if dash > 0 {
            var low = a32_register(token.substring(0, dash))
            var high = a32_register(token.substring(dash + 1, token.length - dash - 1))
            if low < 0 || high < 0 || high < low {
                return -1
            }
            var bit = low
            while bit <= high {
                mask = mask | (1 << bit)
                bit += 1
            }
            continue
        }
        var single = a32_register(token)
        if single < 0 {
            return -1
        }
        mask = mask | (1 << single)
    }
    return mask
}

/* 解析访存地址（模式 2 / 模式 3 共用） */
export function a32_parse_address(text: string): A32Address {
    var result = new A32Address()
    var trimmed = asm_trim(text)
    if trimmed.length < 3 || trimmed.charCodeAt(0) != '[' {
        return result
    }
    var close = trimmed.indexOf("]")
    if close < 0 {
        return result
    }
    var inside = asm_trim(trimmed.substring(1, close - 1))
    var after = asm_trim(trimmed.substring(close + 1, trimmed.length - close - 1))
    if after.length > 0 && after.charCodeAt(after.length - 1) == '!' {
        result.writeBack = true
        after = asm_trim(after.substring(0, after.length - 1))
    }
    if after.length > 0 {
        if after.charCodeAt(0) != ',' {
            return result
        }
        /* 后索引：[Rn], #imm */
        result.preIndexed = false
        var post = asm_trim(after.substring(1, after.length - 1))
        if !a32_parse_address_offset(post, result) {
            return result
        }
        var base_post = asm_trim(inside)
        var base_register_post = a32_register(base_post)
        if base_register_post < 0 {
            return result
        }
        result.base = base_register_post
        result.valid = true
        return result
    }
    var parts = asm_split_operands(inside)
    if parts.length == 0 {
        return result
    }
    var base_register = a32_register(parts[0])
    if base_register < 0 {
        /* [标签] 形式：按 PC 相对处理（装载该地址处的字） */
        result.symbol = parts[0]
        result.base = 15
        result.valid = true
        return result
    }
    result.base = base_register
    if parts.length > 1 {
        var offset_text = parts[1]
        if parts.length > 2 {
            offset_text = parts[1] + " " + parts[2]
        }
        var space = -1
        /* 拆出 "rM, lsl #n" 的移位部分 */
        var sub = asm_split_operands(offset_text)
        var shift_suffix = ""
        if sub.length > 1 {
            shift_suffix = sub[1]
            offset_text = sub[0]
        }
        if !a32_parse_address_offset(offset_text, result) {
            return result
        }
        if shift_suffix.length > 0 {
            var shift_op = new A32Operand2()
            if !a32_parse_shift(shift_suffix, shift_op) {
                return result
            }
            result.shiftType = shift_op.shiftType
            result.shiftImm = shift_op.shiftImm
        }
    }
    result.valid = true
    return result
}

/* 访存的偏移部分："#imm" / "#-imm" / "rM" / "-rM" */
export function a32_parse_address_offset(text: string, result: A32Address): bool {
    var token = asm_trim(text)
    if token.length == 0 {
        return true
    }
    if token.charCodeAt(0) == '#' {
        var literal = asm_trim(token.substring(1, token.length - 1))
        if !asm_is_number(literal) {
            return false
        }
        result.offset = asm_number(literal)
        if result.offset < 0 {
            result.add = false
            result.offset = 0 - result.offset
        }
        return true
    }
    var negative = false
    if token.charCodeAt(0) == '-' {
        negative = true
        token = asm_trim(token.substring(1, token.length - 1))
    } else if token.charCodeAt(0) == '+' {
        token = asm_trim(token.substring(1, token.length - 1))
    }
    var register = a32_register(token)
    if register < 0 {
        return false
    }
    result.offsetIsRegister = true
    result.offsetReg = register
    if negative {
        result.add = false
    }
    return true
}

/* ARM 语法里 '#' 是立即数前缀，不能当注释起始符（与 x64 的 Intel 语法不同）；
 * 这里只把 ';'、'@'、'//' 视为注释。 */
export function a32_strip_comment(line: string): string {
    if line == nil {
        return ""
    }
    var in_string = false
    var index = 0
    while index < line.length {
        var code = line.charCodeAt(index)
        if in_string {
            if code == '\\' {
                index += 2
                continue
            }
            if code == '"' {
                in_string = false
            }
            index += 1
            continue
        }
        if code == '"' {
            in_string = true
            index += 1
            continue
        }
        if code == ';' || code == '@' {
            return line.substring(0, index)
        }
        if code == '/' && index + 1 < line.length && line.charCodeAt(index + 1) == '/' {
            return line.substring(0, index)
        }
        index += 1
    }
    return line
}

/* 把从 index 开始的操作数拼回去（寄存器列表 {r4, lr} 会被逗号切开） */
export function a32_join_from(operands: Vector<string>, index: int): string {
    var text = ""
    var cursor = index
    while cursor < operands.length {
        if text.length > 0 {
            text = text + ", "
        }
        text = text + operands[cursor]
        cursor += 1
    }
    return text
}

/* 拼接访存地址：后索引形式 [Rn], #imm 会被逗号切成多个操作数，这里拼回去 */
export function a32_address_text(operands: Vector<string>, index: int): string {
    var text = asm_trim(operands[index])
    var cursor = index + 1
    while cursor < operands.length {
        text = text + ", " + asm_trim(operands[cursor])
        cursor += 1
    }
    return text
}

/* -------------------------------------------------------------- 汇编器 */

export class ArmAsmAssembler {
    var context: SemanticContext
    var sourcePath: string
    var text: string
    /* 代码镜像容器：复用 ArmCodeGenerator 的缓冲 / 符号表 */
    var image: ArmCodeGenerator
    var errors: int = 0
    /* 0=.text 1=.rodata/.data */
    var currentSection: int = 0
    var symbolSections: Map<string, int> = new Map<string, int>()
    /* 待回填的分支（函数内标签，按 A32 的 PC+8 约定） */
    var branchPositions: Vector<int>
    var branchNames: Vector<string>
    /* 待回填的 adr（add/sub Rd, pc, #偏移） */
    var adrPositions: Vector<int>
    var adrNames: Vector<string>
    var adrRegisters: Vector<int>
    var adrConditions: Vector<int>
    /* 文字池：ldr Rd, =expr */
    var poolPositions: Vector<int>
    var poolValues: Vector<int>
    var poolSymbols: Vector<string>

    init(context: SemanticContext, source_path: string, text: string,
         image: ArmCodeGenerator) {
        this.context = context
        this.sourcePath = source_path
        this.text = text
        this.image = image
        this.errors = 0
        this.currentSection = 0
        this.symbolSections = new Map<string, int>()
        this.branchPositions = []
        this.branchNames = []
        this.adrPositions = []
        this.adrNames = []
        this.adrRegisters = []
        this.adrConditions = []
        this.poolPositions = []
        this.poolValues = []
        this.poolSymbols = []
    }

    /* 汇编入口：成功返回 true。 */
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
        this.flushPool()
        this.resolveBranches()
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

    emitWord(value: int) {
        this.image.text.emitInt32(value & 0xFFFFFFFF)
    }

    emitDataByte(value: int) {
        this.image.rodata.emitByte(value & 255)
    }

    emitDataWord(value: int) {
        this.image.rodata.emitInt32(value & 0xFFFFFFFF)
    }

    /* ------------------------------------------------------------ 标签 */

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

    /* 分支回填：A32 的分支位移相对"本条指令 + 8" */
    resolveBranches() {
        var index = 0
        while index < this.branchPositions.length {
            var at = this.branchPositions[index]
            var target = this.image.text.labelOffset(this.branchNames[index])
            if target < 0 {
                this.fail("汇编：未定义的分支标签 '" + this.branchNames[index] + "'", 0)
                index += 1
                continue
            }
            var delta = (target - (at + 8)) / 4
            var word = this.image.text.buffer.getUint32(at)
            this.image.text.buffer.setUint32(at, (word & 0xFF000000) | (delta & 0xFFFFFF))
            index += 1
        }
        var adr_index = 0
        while adr_index < this.adrPositions.length {
            var adr_at = this.adrPositions[adr_index]
            var adr_target = this.image.text.labelOffset(this.adrNames[adr_index])
            if adr_target < 0 {
                this.fail("汇编：adr 的目标标签未定义 '" + this.adrNames[adr_index] + "'", 0)
                adr_index += 1
                continue
            }
            var offset = adr_target - (adr_at + 8)
            var opcode = 4
            if offset < 0 {
                opcode = 2
                offset = 0 - offset
            }
            var encoded = a32_encode_immediate(offset)
            if encoded < 0 {
                this.fail("汇编：adr 偏移无法编码（超出 8 位旋转立即数）", 0)
                adr_index += 1
                continue
            }
            var rd = this.adrRegisters[adr_index]
            var cond = this.adrConditions[adr_index]
            this.image.text.buffer.setUint32(adr_at,
                                             (cond << 28) | (1 << 25) | (opcode << 21) |
                                             (15 << 16) | (rd << 12) | encoded)
            adr_index += 1
        }
    }

    /* 文字池：把 =expr 的常量 / 符号发到 .text 末尾并回填 ldr 的 imm12 */
    flushPool() {
        if this.poolPositions.length == 0 {
            return
        }
        var pool_start = this.position()
        var index = 0
        while index < this.poolPositions.length {
            var at = this.poolPositions[index]
            var offset = pool_start + 4 * index - (at + 8)
            var word = this.image.text.buffer.getUint32(at)
            this.image.text.buffer.setUint32(at, (word & 0xFFFFF000) | (offset & 0xFFF))
            if this.poolSymbols[index].length > 0 {
                this.image.encoder.fixups.push(new ArmFixup(this.position(),
                                                            ArmFixupKind.AfkAbs32,
                                                            this.poolSymbols[index]))
            }
            this.emitWord(this.poolValues[index])
            index += 1
        }
        this.poolPositions = []
        this.poolValues = []
        this.poolSymbols = []
    }

    /* ldr Rd, =expr */
    emitLiteralLoad(rd: int, expression: string, line_number: int) {
        var value = 0
        var symbol = ""
        var token = asm_trim(expression)
        if token.length > 0 && asm_is_number(token) {
            value = asm_number(token)
        } else if a32_register(token) >= 0 {
            value = a32_register(token)
        } else {
            symbol = token
        }
        this.poolPositions.push(this.position())
        this.poolValues.push(value)
        this.poolSymbols.push(symbol)
        this.emitWord(0xE59F0000 | ((rd & 15) << 12))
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
           name == ".arm" || name == ".syntax" || name == ".type" ||
           name == ".size" || name == ".fpu" || name == ".cpu" || name == ".arch" ||
           name == ".eabi_attribute" {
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
        if name == ".quad" || name == ".8byte" {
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
                this.emitDataByte(0)
                index += 1
            }
            return
        }
        if name == ".align" || name == ".p2align" || name == ".balign" {
            this.emitAlignment(rest, line_number)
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
            if asm_is_number(token) {
                var value = asm_number(token)
                if width == 1 {
                    this.emitDataByte(value & 255)
                } else if width == 2 {
                    this.emitDataByte(value & 255)
                    this.emitDataByte((value >> 8) & 255)
                } else if width == 8 {
                    this.emitDataWord(value)
                    this.emitDataWord(0)
                } else {
                    this.emitDataWord(value)
                }
                continue
            }
            /* 符号：只支持 .word 且在 .rodata 里作为本文件内符号引用 */
            this.fail("汇编：数据伪指令暂只支持常数 '" + token + "'", line_number)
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
                    this.emitDataByte(10)
                } else if next == 't' {
                    this.emitDataByte(9)
                } else if next == 'r' {
                    this.emitDataByte(13)
                } else if next == '0' {
                    this.emitDataByte(0)
                } else {
                    this.emitDataByte(next)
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

    emitAlignment(rest: string, line_number: int) {
        var token = asm_trim(rest)
        if !asm_is_number(token) {
            this.fail("汇编：对齐参数错误", line_number)
            return
        }
        var alignment = asm_number(token)
        var boundary = 4
        if alignment > 0 {
            boundary = 1
            var bit = 0
            while bit < alignment {
                boundary = boundary * 2
                bit += 1
            }
        }
        if this.currentSection == 0 {
            while this.position() % boundary != 0 {
                this.image.text.emitByte(0)
            }
            return
        }
        while this.image.rodata.position() % boundary != 0 {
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
            this.fail("汇编：未知 ARM 指令 '" + mnemonic + "'", line_number)
            return
        }
        var operands = asm_split_operands(rest)
        var opcode = a32_data_opcode(info.base)
        if opcode >= 0 {
            this.emitDataProcessing(info, opcode, operands, line_number)
            return
        }
        this.dispatchSpecial(info, operands, line_number)
    }

    /* 数据处理：and eor sub rsb add adc sbc rsc tst teq cmp cmn orr mov bic mvn */
    emitDataProcessing(info: A32Mnemonic, opcode: int, operands: Vector<string>,
                       line_number: int) {
        var is_compare = opcode == 8 || opcode == 9 || opcode == 10 || opcode == 11
        var rn = 0
        var rd = 0
        var operand2_text = ""
        if is_compare {
            if operands.length < 2 {
                this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
                return
            }
            rn = a32_register(operands[0])
            operand2_text = operands[1]
        } else if opcode == 13 || opcode == 15 {
            /* mov / mvn：只有 Rd, op2 */
            if operands.length < 2 {
                this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
                return
            }
            rd = a32_register(operands[0])
            operand2_text = operands[1]
        } else {
            if operands.length < 3 {
                this.fail("汇编：" + info.base + " 需要 3 个操作数", line_number)
                return
            }
            rd = a32_register(operands[0])
            rn = a32_register(operands[1])
            operand2_text = operands[2]
        }
        /* mov Rd, Rm, lsl #n：移位后缀被逗号切成了后续操作数，拼回去 */
        var extra = 3
        if is_compare {
            extra = 2
        } else if opcode == 13 || opcode == 15 {
            extra = 2
        }
        while extra < operands.length {
            operand2_text = operand2_text + ", " + operands[extra]
            extra += 1
        }
        if rn < 0 && !is_compare {
            this.fail("汇编：操作数必须是寄存器", line_number)
            return
        }
        if rd < 0 && !is_compare {
            this.fail("汇编：目标必须是寄存器", line_number)
            return
        }
        /* 立即数不能编码时：mov ↔ mvn 取反（两条都是"单源"指令），其余报错 */
        var op2 = a32_parse_operand2(operand2_text)
        if op2.isValid && op2.isImmediate && a32_encode_immediate(op2.immediate) < 0 {
            if opcode == 13 || opcode == 15 {
                op2.immediate = (0 - op2.immediate - 1) & 0xFFFFFFFF
                if opcode == 13 {
                    opcode = 15
                } else {
                    opcode = 13
                }
            }
        }
        if !op2.isValid {
            if op2.isImmediate && (opcode == 13 || opcode == 15) {
                this.fail("汇编：立即数超出编码范围", line_number)
                return
            }
            if op2.symbol.length > 0 && (opcode == 13 || opcode == 15) {
                /* mov Rd, symbol → ldr Rd, =symbol */
                this.emitLiteralLoad(rd, op2.symbol, line_number)
                return
            }
            this.fail("汇编：无法解析操作数 2 '" + operand2_text + "'", line_number)
            return
        }
        var encoded = a32_encode_operand2(op2)
        if encoded < 0 {
            this.fail("汇编：操作数 2 无法编码 '" + operand2_text + "'", line_number)
            return
        }
        var set_flags = info.setFlags || is_compare
        var word = (info.cond << 28) | (opcode << 21) | (rn << 16) | (rd << 12) | encoded
        if op2.isImmediate {
            /* I 位：位 25 表示操作数 2 是立即数（编码时最易漏掉的一位） */
            word = word | (1 << 25)
        }
        if set_flags {
            word = word | (1 << 20)
        }
        this.emitWord(word)
    }

    /* 其余指令按族分发 */
    dispatchSpecial(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        var base = info.base
        if base == "nop" {
            this.emitWord(0xE1A00000)
            return
        }
        if base == "b" || base == "bl" {
            this.emitBranch(info, operands, line_number)
            return
        }
        if base == "bx" || base == "blx" {
            this.emitBranchExchange(info, operands, line_number)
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
        if base == "mul" || base == "mla" || base == "umull" || base == "umlal" ||
           base == "smull" || base == "smlal" {
            this.emitMultiply(info, operands, line_number)
            return
        }
        if base == "ldr" || base == "str" || base == "ldrb" || base == "strb" {
            this.emitLoadStoreWord(info, operands, line_number)
            return
        }
        if base == "ldrh" || base == "strh" || base == "ldrsb" || base == "ldrsh" {
            this.emitLoadStoreHalf(info, operands, line_number)
            return
        }
        if base == "ldrd" || base == "strd" {
            this.emitLoadStoreDouble(info, operands, line_number)
            return
        }
        if base == "ldm" || base == "stm" || base == "ldmia" || base == "ldmib" ||
           base == "ldmda" || base == "ldmdb" || base == "stmia" || base == "stmib" ||
           base == "stmda" || base == "stmdb" || base == "ldmfd" || base == "ldmfa" ||
           base == "ldmed" || base == "ldmea" || base == "stmfd" || base == "stmfa" ||
           base == "stmed" || base == "stmea" {
            this.emitBlockTransfer(info, operands, line_number)
            return
        }
        if base == "push" || base == "pop" {
            this.emitPushPop(info, operands, line_number)
            return
        }
        if base == "swp" || base == "swpb" {
            this.emitSwap(info, operands, line_number)
            return
        }
        if base == "mrs" || base == "msr" {
            this.emitStatus(info, operands, line_number)
            return
        }
        if base == "clz" {
            if operands.length < 2 {
                this.fail("汇编：clz 需要 2 个操作数", line_number)
                return
            }
            var clz_rd = a32_register(operands[0])
            var clz_rm = a32_register(operands[1])
            if clz_rd < 0 || clz_rm < 0 {
                this.fail("汇编：clz 操作数必须是寄存器", line_number)
                return
            }
            this.emitWord((info.cond << 28) | 0x016F0F10 | (clz_rd << 12) | clz_rm)
            return
        }
        if base == "swi" || base == "svc" {
            var value = 0
            if operands.length > 0 {
                var token = asm_trim(operands[0])
                if token.length > 0 && token.charCodeAt(0) == '#' {
                    token = asm_trim(token.substring(1, token.length - 1))
                }
                if asm_is_number(token) {
                    value = asm_number(token)
                }
            }
            this.emitWord((info.cond << 28) | 0x0F000000 | (value & 0xFFFFFF))
            return
        }
        if base == "bkpt" {
            var imm = 0
            if operands.length > 0 && asm_is_number(asm_trim(operands[0])) {
                imm = asm_number(asm_trim(operands[0]))
            }
            this.emitWord((info.cond << 28) | 0x01200070 | ((imm & 0xFFF0) << 4) | (imm & 15))
            return
        }
        if base == "qadd" || base == "qsub" || base == "qdadd" || base == "qdsub" {
            this.emitSaturating(info, operands, line_number)
            return
        }
        if base == "sdiv" || base == "udiv" {
            this.emitDivide(info, operands, line_number)
            return
        }
        if base == "smulbb" || base == "smulbt" || base == "smultb" || base == "smultt" ||
           base == "smlabb" || base == "smlabt" || base == "smlatb" || base == "smlatt" {
            this.emitHalfwordMultiply(info, operands, line_number)
            return
        }
        if base == "lsl" || base == "lsr" || base == "asr" || base == "ror" {
            this.emitShiftAlias(info, operands, line_number)
            return
        }
        this.fail("汇编：尚未实现的指令 '" + base + "'", line_number)
    }

    /* lsl/lsr/asr/ror Rd, Rm, #imm|Rs：等价于 mov Rd, Rm, <移位> */
    emitShiftAlias(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 3 {
            this.fail("汇编：" + info.base + " 需要 3 个操作数", line_number)
            return
        }
        var rd = a32_register(operands[0])
        var rm = a32_register(operands[1])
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
        var third = asm_trim(operands[2])
        if third.length > 0 && third.charCodeAt(0) == '#' {
            third = asm_trim(third.substring(1, third.length - 1))
            if !asm_is_number(third) {
                this.fail("汇编：移位量格式错误", line_number)
                return
            }
            shift.shiftImm = asm_number(third)
        } else {
            var shift_register = a32_register(third)
            if shift_register < 0 {
                this.fail("汇编：移位量必须是寄存器或立即数", line_number)
                return
            }
            shift.shiftReg = shift_register
        }
        var encoded = a32_encode_operand2(shift)
        if encoded < 0 {
            this.fail("汇编：移位操作数无法编码", line_number)
            return
        }
        this.emitWord((info.cond << 28) | (13 << 21) | (rd << 12) | encoded)
    }

    /* b / bl：函数内标签就地回填，bl 外部符号登记 R_ARM_CALL */
    emitBranch(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 1 {
            this.fail("汇编：分支缺少目标", line_number)
            return
        }
        var target = asm_trim(operands[0])
        var link = 0
        if info.base == "bl" {
            link = 1
        }
        if target.length > 0 && target.charCodeAt(0) == '#' {
            var literal = asm_trim(target.substring(1, target.length - 1))
            if !asm_is_number(literal) {
                this.fail("汇编：分支目标格式错误", line_number)
                return
            }
            var delta = asm_number(literal) / 4
            this.emitWord((info.cond << 28) | (0x0A000000 | (link << 24)) | (delta & 0xFFFFFF))
            return
        }
        /* 符号：先按本地标签回填；resolveBranches 找不到再退化成外部调用 */
        if link == 0 {
            this.branchPositions.push(this.position())
            this.branchNames.push(target)
            this.emitWord((info.cond << 28) | 0x0A000000)
            return
        }
        this.image.encoder.fixups.push(new ArmFixup(this.position(), ArmFixupKind.AfkCall,
                                                     target))
        this.emitWord((info.cond << 28) | 0x0B000000 | 0x00FFFFFE)
    }

    emitBranchExchange(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 1 {
            this.fail("汇编：" + info.base + " 需要寄存器操作数", line_number)
            return
        }
        var rm = a32_register(asm_trim(operands[0]))
        if rm < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        var link = 0
        if info.base == "blx" {
            link = 1
        }
        this.emitWord((info.cond << 28) | 0x012FFF10 | (link << 5) | rm)
    }

    /* adr Rd, label：等价于 add/sub Rd, pc, #(label - 本指令 - 8)，偏移在收尾时算 */
    emitAdr(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：adr 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(asm_trim(operands[0]))
        if rd < 0 {
            this.fail("汇编：adr 的目标必须是寄存器", line_number)
            return
        }
        var target = asm_trim(operands[1])
        if target.charCodeAt(0) == '#' {
            /* adr Rd, #imm：直接按 add Rd, pc, #imm 编码 */
            var literal = asm_trim(target.substring(1, target.length - 1))
            if !asm_is_number(literal) {
                this.fail("汇编：adr 的立即数格式错误", line_number)
                return
            }
            var value = asm_number(literal)
            var opcode = 4
            if value < 0 {
                opcode = 2
                value = 0 - value
            }
            var encoded = a32_encode_immediate(value)
            if encoded < 0 {
                this.fail("汇编：adr 的立即数无法编码", line_number)
                return
            }
            this.emitWord((info.cond << 28) | (1 << 25) | (opcode << 21) | (15 << 16) |
                          (rd << 12) | encoded)
            return
        }
        this.adrPositions.push(this.position())
        this.adrNames.push(target)
        this.adrRegisters.push(rd)
        this.adrConditions.push(info.cond)
        this.emitWord((info.cond << 28) | 0x028F0000 | (rd << 12))
    }

    /* movw / movt */
    emitMoveWide(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var rd = a32_register(asm_trim(operands[0]))
        if rd < 0 {
            this.fail("汇编：" + info.base + " 的目标必须是寄存器", line_number)
            return
        }
        var token = asm_trim(operands[1])
        if token.length > 0 && token.charCodeAt(0) == '#' {
            token = asm_trim(token.substring(1, token.length - 1))
        }
        if !asm_is_number(token) {
            this.fail("汇编：" + info.base + " 需要立即数", line_number)
            return
        }
        var imm = asm_number(token) & 0xFFFF
        var base_word = 0xE3000000
        if info.base == "movt" {
            base_word = 0xE3400000
        }
        this.emitWord((info.cond << 28) | (base_word & 0x0FFFFFFF) |
                      ((imm & 0xF000) << 4) | (rd << 12) | (imm & 0x0FFF))
    }

    /* mul mla umull umlal smull smlal */
    emitMultiply(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        var base = info.base
        var s = 0
        if info.setFlags {
            s = 1
        }
        if base == "mul" || base == "mla" {
            var needed = 3
            if base == "mla" {
                needed = 4
            }
            if operands.length < needed {
                this.fail("汇编：" + base + " 操作数不足", line_number)
                return
            }
            var rd = a32_register(operands[0])
            var rm = a32_register(operands[1])
            var rs = a32_register(operands[2])
            if rd < 0 || rm < 0 || rs < 0 {
                this.fail("汇编：乘法操作数必须是寄存器", line_number)
                return
            }
            var rn = 0
            if base == "mla" {
                rn = a32_register(operands[3])
                if rn < 0 {
                    this.fail("汇编：mla 的第 4 个操作数必须是寄存器", line_number)
                    return
                }
            }
            var word = (info.cond << 28) | (s << 20) | (rd << 16) | (rn << 12) |
                       (rs << 8) | 0x90 | rm
            if base == "mla" {
                word = word | (1 << 21)
            }
            this.emitWord(word)
            return
        }
        /* 长乘法：RdLo, RdHi, Rm, Rs */
        if operands.length < 4 {
            this.fail("汇编：" + base + " 需要 4 个操作数", line_number)
            return
        }
        var rdlo = a32_register(operands[0])
        var rdhi = a32_register(operands[1])
        var rm2 = a32_register(operands[2])
        var rs2 = a32_register(operands[3])
        if rdlo < 0 || rdhi < 0 || rm2 < 0 || rs2 < 0 {
            this.fail("汇编：长乘法的操作数必须是寄存器", line_number)
            return
        }
        var unsigned = 1
        if base == "smull" || base == "smlal" {
            unsigned = 0
        }
        var accumulate = 0
        if base == "umlal" || base == "smlal" {
            accumulate = 1
        }
        /* 长乘法：位 22 = U（无符号），位 21 = A（累加），位 20 = S */
        this.emitWord((info.cond << 28) | 0x00800090 | (s << 20) | (rdhi << 16) |
                      (rdlo << 12) | (rs2 << 8) | (unsigned << 22) | (accumulate << 21) |
                      rm2)
    }

    /* ldr/str/ldrb/strb（模式 2） */
    emitLoadStoreWord(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var load = 0
        if info.base == "ldr" || info.base == "ldrb" {
            load = 1
        }
        var byte_transfer = 0
        if info.base == "ldrb" || info.base == "strb" {
            byte_transfer = 1
        }
        var target = asm_trim(operands[1])
        /* ldr Rd, =expr */
        if target.length > 0 && target.charCodeAt(0) == '=' {
            if load == 0 {
                this.fail("汇编：只有 ldr 支持 =expr 形式", line_number)
                return
            }
            var rd_literal = a32_register(asm_trim(operands[0]))
            if rd_literal < 0 {
                this.fail("汇编：ldr 的目标必须是寄存器", line_number)
                return
            }
            this.emitLiteralLoad(rd_literal,
                                 asm_trim(target.substring(1, target.length - 1)),
                                 line_number)
            return
        }
        var rd = a32_register(asm_trim(operands[0]))
        if rd < 0 {
            this.fail("汇编：" + info.base + " 的目标必须是寄存器", line_number)
            return
        }
        var address = a32_parse_address(a32_address_text(operands, 1))
        if !address.valid {
            this.fail("汇编：无法解析地址 '" + target + "'", line_number)
            return
        }
        if address.symbol.length > 0 {
            /* ldr Rd, [标签]：PC 相对装载该地址处的字，偏移回填成绝对差值 */
            this.fail("汇编：暂不支持 [标签] 形式，请用 ldr Rd, =符号", line_number)
            return
        }
        var word = (info.cond << 28) | 0x04000000 | (load << 20) |
                   (address.base << 16) | (rd << 12)
        if address.preIndexed {
            word = word | (1 << 24)
        }
        if address.writeBack {
            word = word | (1 << 21)
        }
        if address.add {
            word = word | (1 << 23)
        }
        word = word | (byte_transfer << 22)
        if address.offsetIsRegister {
            word = word | (1 << 25) | ((address.shiftImm & 31) << 7) |
                   (address.shiftType << 5) | (address.offsetReg & 15)
        } else {
            if address.offset > 4095 {
                this.fail("汇编：访存偏移超出 12 位", line_number)
                return
            }
            word = word | (address.offset & 0xFFF)
        }
        this.emitWord(word)
    }

    /* ldrh/strh/ldrsb/ldrsh（模式 3） */
    emitLoadStoreHalf(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var load = 1
        if info.base == "strh" {
            load = 0
        }
        var signed_transfer = 0
        var half = 1
        if info.base == "ldrsb" {
            signed_transfer = 1
            half = 0
        }
        if info.base == "ldrsh" {
            signed_transfer = 1
            half = 1
        }
        var rd = a32_register(asm_trim(operands[0]))
        if rd < 0 {
            this.fail("汇编：" + info.base + " 的目标必须是寄存器", line_number)
            return
        }
        var address = a32_parse_address(a32_address_text(operands, 1))
        if !address.valid {
            this.fail("汇编：无法解析地址", line_number)
            return
        }
        var word = (info.cond << 28) | (load << 20) | (address.base << 16) | (rd << 12) |
                   (1 << 7) | (signed_transfer << 6) | (half << 5) | (1 << 4)
        if address.preIndexed {
            word = word | (1 << 24)
        }
        if address.writeBack {
            word = word | (1 << 21)
        }
        if address.add {
            word = word | (1 << 23)
        }
        if address.offsetIsRegister {
            word = word | (1 << 22) | (address.offsetReg & 15)
        } else {
            if address.offset > 255 {
                this.fail("汇编：半字访存偏移超出 8 位", line_number)
                return
            }
            word = word | ((address.offset & 0xF0) << 4) | (address.offset & 0x0F)
        }
        this.emitWord(word)
    }

    /* ldrd/strd：模式 3 的扩展（imm4H 在 bit11-8） */
    emitLoadStoreDouble(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var load = 1
        if info.base == "strd" {
            load = 0
        }
        var rd = a32_register(asm_trim(operands[0]))
        if rd < 0 || rd > 13 {
            this.fail("汇编：ldrd/strd 的目标必须是 r0-r13", line_number)
            return
        }
        var address = a32_parse_address(a32_address_text(operands, 1))
        if !address.valid {
            this.fail("汇编：无法解析地址", line_number)
            return
        }
        if address.offsetIsRegister {
            this.fail("汇编：ldrd/strd 暂只支持立即数偏移", line_number)
            return
        }
        if address.offset > 255 {
            this.fail("汇编：ldrd/strd 偏移超出 8 位", line_number)
            return
        }
        var word = (info.cond << 28) | (1 << 22) | (load << 20) | (address.base << 16) |
                   (rd << 12) | ((address.offset & 0xF0) << 4) | 0xD0 |
                   (address.offset & 0x0F)
        if address.preIndexed {
            word = word | (1 << 24)
        }
        if address.writeBack {
            word = word | (1 << 21)
        }
        if address.add {
            word = word | (1 << 23)
        }
        this.emitWord(word)
    }

    /* ldm/stm：ia ib da db + !/^ */
    emitBlockTransfer(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        var load = 0
        var base = info.base
        if base == "ldm" {
            load = 1
        }
        /* 块传送模式：ia/ib/da/db 以及栈别名 fd/fa/ed/ea
         * （别名与真实模式的关系取决于 load，与 ARM ARM 的等价表一致） */
        var mode = "ia"
        var suffix = ""
        if base.length > 3 {
            suffix = base.substring(3, base.length - 3)
        }
        if suffix == "ib" {
            mode = "ib"
        } else if suffix == "da" {
            mode = "da"
        } else if suffix == "db" {
            mode = "db"
        } else if suffix == "fd" {
            if load == 1 {
                mode = "ia"
            } else {
                mode = "db"
            }
        } else if suffix == "ed" {
            if load == 1 {
                mode = "ib"
            } else {
                mode = "da"
            }
        } else if suffix == "fa" {
            if load == 1 {
                mode = "da"
            } else {
                mode = "ib"
            }
        } else if suffix == "ea" {
            if load == 1 {
                mode = "db"
            } else {
                mode = "ia"
            }
        } else {
            mode = "ia"
        }
        var rn_text = asm_trim(operands[0])
        if rn_text.length > 0 && rn_text.charCodeAt(rn_text.length - 1) == '!' {
            /* stmdb sp!, {...}：写回符号在基址寄存器后面 */
            rn_text = asm_trim(rn_text.substring(0, rn_text.length - 1))
        }
        var rn = a32_register(rn_text)
        if rn < 0 {
            this.fail("汇编：块传送的基址必须是寄存器", line_number)
            return
        }
        var list_text = a32_join_from(operands, 1)
        var write_back = false
        if list_text.length > 0 && list_text.charCodeAt(list_text.length - 1) == '!' {
            write_back = true
            list_text = asm_trim(list_text.substring(0, list_text.length - 1))
        }
        var user_bank = false
        if list_text.length > 0 && list_text.charCodeAt(list_text.length - 1) == '^' {
            user_bank = true
            list_text = asm_trim(list_text.substring(0, list_text.length - 1))
        }
        var mask = a32_register_list(list_text)
        if mask < 0 {
            this.fail("汇编：寄存器列表格式错误", line_number)
            return
        }
        var p = 1
        var u = 1
        if mode == "ia" {
            p = 0
            u = 1
        } else if mode == "ib" {
            p = 1
            u = 1
        } else if mode == "da" {
            p = 0
            u = 0
        } else {
            p = 1
            u = 0
        }
        var word = (info.cond << 28) | 0x08000000 | (p << 24) | (u << 23) | (load << 20) |
                   (rn << 16) | (mask & 0xFFFF)
        if write_back {
            word = word | (1 << 21)
        }
        if user_bank {
            word = word | (1 << 22)
        }
        this.emitWord(word)
    }

    /* push/pop 别名 */
    emitPushPop(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 1 {
            this.fail("汇编：" + info.base + " 缺少寄存器列表", line_number)
            return
        }
        var mask = a32_register_list(a32_join_from(operands, 0))
        if mask < 0 {
            this.fail("汇编：寄存器列表格式错误", line_number)
            return
        }
        if info.base == "push" {
            this.emitWord((info.cond << 28) | 0x092D0000 | (mask & 0xFFFF))
            return
        }
        this.emitWord((info.cond << 28) | 0x08BD0000 | (mask & 0xFFFF))
    }

    /* swp/swpb */
    emitSwap(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 3 {
            this.fail("汇编：swp 需要 3 个操作数", line_number)
            return
        }
        var rd = a32_register(operands[0])
        var rm = a32_register(operands[1])
        var address = a32_parse_address(operands[2])
        if rd < 0 || rm < 0 || !address.valid {
            this.fail("汇编：swp 操作数格式错误", line_number)
            return
        }
        var byte_flag = 0
        if info.base == "swpb" {
            byte_flag = 1
        }
        this.emitWord((info.cond << 28) | 0x01000090 | (address.base << 16) | (rd << 12) |
                      (byte_flag << 22) | rm)
    }

    /* mrs / msr */
    emitStatus(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 2 {
            this.fail("汇编：" + info.base + " 需要 2 个操作数", line_number)
            return
        }
        if info.base == "mrs" {
            var rd = a32_register(operands[0])
            var psr = asm_trim(operands[1])
            if rd < 0 {
                this.fail("汇编：mrs 的目标必须是寄存器", line_number)
                return
            }
            var use_spsr = 0
            if psr == "spsr" {
                use_spsr = 1
            }
            this.emitWord((info.cond << 28) | 0x010F0000 | (use_spsr << 22) | (rd << 12))
            return
        }
        /* msr：msr cpsr_<字段>, 寄存器/立即数 */
        var field = operands[0]
        var mask = 0
        if field == "cpsr" || field == "apsr" {
            mask = 0xF
        } else if field == "cpsr_f" {
            mask = 0x8
        } else if field == "cpsr_c" {
            mask = 0x1
        } else if field == "cpsr_x" {
            mask = 0x2
        } else if field == "cpsr_s" {
            mask = 0x4
        } else {
            mask = 0xF
        }
        var source = asm_trim(operands[1])
        var rm = a32_register(source)
        if rm >= 0 {
            this.emitWord((info.cond << 28) | 0x0129F000 | (mask << 16) | rm)
            return
        }
        if source.length > 0 && source.charCodeAt(0) == '#' {
            source = asm_trim(source.substring(1, source.length - 1))
            if !asm_is_number(source) {
                this.fail("汇编：msr 的立即数格式错误", line_number)
                return
            }
            var encoded = a32_encode_immediate(asm_number(source))
            if encoded < 0 {
                this.fail("汇编：msr 的立即数无法编码", line_number)
                return
            }
            this.emitWord((info.cond << 28) | 0x0329F000 | (mask << 16) | encoded)
            return
        }
        this.fail("汇编：msr 的源操作数格式错误", line_number)
    }

    /* qadd/qsub/qdadd/qdsub */
    emitSaturating(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 3 {
            this.fail("汇编：" + info.base + " 需要 3 个操作数", line_number)
            return
        }
        var rd = a32_register(operands[0])
        var rm = a32_register(operands[1])
        var rn = a32_register(operands[2])
        if rd < 0 || rm < 0 || rn < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        var opcode = 0
        if info.base == "qadd" {
            opcode = 0
        } else if info.base == "qsub" {
            opcode = 2
        } else if info.base == "qdadd" {
            opcode = 1
        } else {
            opcode = 3
        }
        this.emitWord((info.cond << 28) | 0x01000050 | (opcode << 21) | (rn << 16) |
                      (rd << 12) | rm)
    }

    /* sdiv / udiv（ARMv7 的整数除法扩展） */
    emitDivide(info: A32Mnemonic, operands: Vector<string>, line_number: int) {
        if operands.length < 3 {
            this.fail("汇编：" + info.base + " 需要 3 个操作数", line_number)
            return
        }
        var rd = a32_register(operands[0])
        var rn = a32_register(operands[1])
        var rm = a32_register(operands[2])
        if rd < 0 || rn < 0 || rm < 0 {
            this.fail("汇编：" + info.base + " 的操作数必须是寄存器", line_number)
            return
        }
        var base_word = 0x0710F010
        if info.base == "udiv" {
            base_word = 0x0730F010
        }
        this.emitWord((info.cond << 28) | (base_word & 0x0FFFFFFF) | (rd << 16) |
                      (rm << 8) | rn)
    }

    /* smul<x><y> / smla<x><y> */
    emitHalfwordMultiply(info: A32Mnemonic, operands: Vector<string>,
                         line_number: int) {
        var base = info.base
        var accumulate = 0
        if base.substring(0, 4) == "smla" {
            accumulate = 1
        }
        if operands.length < 3 {
            this.fail("汇编：" + base + " 操作数不足", line_number)
            return
        }
        var rd = a32_register(operands[0])
        var rm = a32_register(operands[1])
        var rs = a32_register(operands[2])
        if rd < 0 || rm < 0 || rs < 0 {
            this.fail("汇编：" + base + " 的操作数必须是寄存器", line_number)
            return
        }
        var rn = 0
        if accumulate == 1 {
            if operands.length < 4 {
                this.fail("汇编：" + base + " 需要 4 个操作数", line_number)
                return
            }
            rn = a32_register(operands[3])
            if rn < 0 {
                this.fail("汇编：" + base + " 的第 4 个操作数必须是寄存器", line_number)
                return
            }
        }
        var suffix = base.substring(base.length - 2, 2)
        var x = 0
        var y = 0
        if suffix == "bb" {
            x = 0
            y = 0
        } else if suffix == "bt" {
            x = 0
            y = 1
        } else if suffix == "tb" {
            x = 1
            y = 0
        } else {
            x = 1
            y = 1
        }
        /* 基字：SMUL<x><y> = 0001 0110，SMLA<x><y> = 0001 0000；
         * 位 6 = x（Rm 取高半字），位 5 = y（Rs 取高半字） */
        var base_word = 0x01600080
        if accumulate == 1 {
            base_word = 0x01000080
        }
        this.emitWord((info.cond << 28) | base_word | (x << 6) | (y << 5) |
                      (rd << 16) | (rn << 12) | (rs << 8) | rm)
    }
}
