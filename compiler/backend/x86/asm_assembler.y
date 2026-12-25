// ============================================================================
// compiler / backend —— 手写汇编输入（.s → 目标文件）
//
// 为什么需要：
//   编译器本身只覆盖语言子集，遇到 SysV 系统调用、特殊指令序列、或要复用
//   现成的手写汇编时，需要直接吃汇编源。这里实现一个"够用且可扩展"的
//   内置汇编器，等价于 C 工具链里的 as：输入 .s，输出 .o。
//
// 与后端的关系：
//   机器码仍然由 X64Encoder 发射（同一个编码器既服务编译器，也服务手写汇编，
//   保证两种来源的目标文件完全一致）。汇编结果直接写进一个
//   X64CodeGenerator 实例（当作"代码镜像"容器），复用它已有的
//   functionOffsets / dataEmitter / globalInitials 与目标文件写出器。
//
// 语法（Intel 风格，小写助记符）：
//   段：   .text / .data / .rodata / .section <名字>
//   声明： .globl 名字 / .global 名字 / .extern 名字        （仅信息性）
//   标签： 名字:                      （可与后续语句同行）
//   数据： .byte / .word / .long / .quad  值[, 值...]
//          .ascii "文本" / .asciz "文本" / .string "文本"
//          .zero 字节数 / .align 对齐
//   指令： nop ret leave syscall int3 cqo
//          push/pop 寄存器
//          call 符号 | call 寄存器 | call [rip+符号]
//          jmp 标签 / jcc 标签（je jne jl jle jg jge jb jae jbe ja js jns jo jno ...）
//          move 族：mov 寄存器,寄存器 / mov 寄存器,立即数 / mov 寄存器,[内存]
//                   mov [内存],寄存器 / lea 寄存器,符号 / lea 寄存器,[rip+符号]
//          算术：  add sub imul and or xor cmp（寄存器,寄存器）
//                   add sub and（寄存器,立即数）
//          test 寄存器,寄存器 / test 寄存器
//          neg not 寄存器 / idiv 寄存器 / shl 寄存器,立即数 / shl 寄存器,cl
//          sar 寄存器,cl / sete 寄存器 ...
//   内存操作数：[rbp-16] [rax+8] [rsp] [rip+符号] [符号]
//   注释： ;  #  //  （字符串内部不算注释）
//
// 约定与限制：
//   * 只做 64 位编码（eax/ecx/al 等别名按 64 位寄存器处理，仅方便书写）；
//   * .data 只支持"一个标签 + 一个标量初值"（目标文件里每个全局占 8 字节，
//     与编译器生成的全局变量布局一致）；需要字节串请放 .rodata；
//   * 引用了本文件没定义的符号 → 登记为未定义符号（交给链接器解析）。
// ============================================================================

/* 段编号（内部状态）：0 = .text，1 = .rodata，2 = .data。
 * 直接用字面量而不是全局常量：旧编译器会把顶层常量初始化展开进同一个
 * 全局初始化函数，常量多了容易触到 254 个临时槽的上限。 */

/* -------------------------------------------------------------- 文本工具 */

/* 去掉行内注释（; # //），双引号内的内容保留。 */
import "backend" { FixupKind }
import "semantic" { SemanticContext }

export function asm_strip_comment(line: string): string {
    if line == nil {
        return ""
    }
    var in_string = false
    var index = 0
    while index < line.length {
        var code = line.charCodeAt(index)
        if in_string {
            if code == '\\' {
                /* 反斜杠：转义字符成对跳过 */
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
        if code == ';' || code == '#' {
            return line.substring(0, index)
        }
        if code == '/' && index + 1 < line.length && line.charCodeAt(index + 1) == '/' {
            return line.substring(0, index)
        }
        index += 1
    }
    return line
}

/* 去掉首尾空白（空格 / 制表 / 回车 / 换行）。 */
export function asm_trim(text: string): string {
    if text == nil {
        return ""
    }
    var start = 0
    var end = text.length
    while start < end {
        var head = text.charCodeAt(start)
        if head == ' ' || head == '\t' || head == '\r' || head == '\n' {
            start += 1
        } else {
            break
        }
    }
    while end > start {
        var tail = text.charCodeAt(end - 1)
        if tail == ' ' || tail == '\t' || tail == '\r' || tail == '\n' {
            end -= 1
        } else {
            break
        }
    }
    return text.substring(start, end - start)
}

/* 第一个空白（空格/制表）的位置；没有则 -1。 */
export function asm_word_end(text: string): int {
    var index = 0
    while index < text.length {
        var code = text.charCodeAt(index)
        if code == ' ' || code == '\t' {
            return index
        }
        index += 1
    }
    return -1
}

/* 字符串形式的整数判定（支持 0x 前缀与正负号）。 */
export function asm_is_number(text: string): bool {
    if text == nil || text.length == 0 {
        return false
    }
    var index = 0
    var first = text.charCodeAt(0)
    if first == '-' || first == '+' {
        index = 1
    }
    if index >= text.length {
        return false
    }
    var hexadecimal = false
    if text.length - index > 1 && text.charCodeAt(index) == '0' &&
       (text.charCodeAt(index + 1) == 'x' || text.charCodeAt(index + 1) == 'X') {
        hexadecimal = true
        index += 2
    }
    if index >= text.length {
        return false
    }
    while index < text.length {
        var code = text.charCodeAt(index)
        if hexadecimal {
            var hex_ok = (code >= '0' && code <= '9') || (code >= 'a' && code <= 'f') ||
                         (code >= 'A' && code <= 'F')
            if !hex_ok {
                return false
            }
        } else {
            if !(code >= '0' && code <= '9') {
                return false
            }
        }
        index += 1
    }
    return true
}

/* 解析整数（调用前先用 asm_is_number 校验）。 */
export function asm_number(text: string): int {
    var index = 0
    var negative = false
    if text.length > 0 {
        var first = text.charCodeAt(0)
        if first == '-' {
            negative = true
            index = 1
        } else if first == '+' {
            index = 1
        }
    }
    var base = 10
    if text.length - index > 1 && text.charCodeAt(index) == '0' &&
       (text.charCodeAt(index + 1) == 'x' || text.charCodeAt(index + 1) == 'X') {
        base = 16
        index += 2
    }
    var value = 0
    while index < text.length {
        var code = text.charCodeAt(index)
        var digit = 0
        if code >= '0' && code <= '9' {
            digit = code - 48
        } else if code >= 'a' && code <= 'f' {
            digit = code - 87
        } else if code >= 'A' && code <= 'F' {
            digit = code - 55
        } else {
            break
        }
        value = value * base + digit
        index += 1
    }
    if negative {
        return 0 - value
    }
    return value
}

/* 按顶层逗号切分操作数（方括号与字符串内的逗号不切）。 */
export function asm_split_operands(text: string): Vector<string> {
    var parts: Vector<string> = []
    var trimmed = asm_trim(text)
    if trimmed.length == 0 {
        return parts
    }
    var depth = 0
    var in_string = false
    var start = 0
    var index = 0
    while index < trimmed.length {
        var code = trimmed.charCodeAt(index)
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
        } else if code == '[' {
            depth += 1
        } else if code == ']' {
            depth -= 1
        } else if code == ',' && depth == 0 {
            parts.push(asm_trim(trimmed.substring(start, index - start)))
            start = index + 1
        }
        index += 1
    }
    parts.push(asm_trim(trimmed.substring(start, trimmed.length - start)))
    return parts
}

/* -------------------------------------------------------------- 名字解析 */

/* 寄存器名 → x86 编码编号；未知返回 -1。
 * 32/16/8 位别名一律按同名 64 位寄存器编码（本汇编器只发射 64 位形式）。 */
export function asm_register_number(name: string): int {
    if name == "rax" || name == "eax" || name == "ax" || name == "al" {
        return 0
    }
    if name == "rcx" || name == "ecx" || name == "cx" || name == "cl" {
        return 1
    }
    if name == "rdx" || name == "edx" || name == "dx" || name == "dl" {
        return 2
    }
    if name == "rbx" || name == "ebx" || name == "bx" || name == "bl" {
        return 3
    }
    if name == "rsp" || name == "esp" || name == "sp" {
        return 4
    }
    if name == "rbp" || name == "ebp" || name == "bp" {
        return 5
    }
    if name == "rsi" || name == "esi" || name == "si" {
        return 6
    }
    if name == "rdi" || name == "edi" || name == "di" {
        return 7
    }
    if name == "r8" || name == "r8d" {
        return 8
    }
    if name == "r9" || name == "r9d" {
        return 9
    }
    if name == "r10" || name == "r10d" {
        return 10
    }
    if name == "r11" || name == "r11d" {
        return 11
    }
    if name == "r12" || name == "r12d" {
        return 12
    }
    if name == "r13" || name == "r13d" {
        return 13
    }
    if name == "r14" || name == "r14d" {
        return 14
    }
    if name == "r15" || name == "r15d" {
        return 15
    }
    return -1
}

/* 条件跳转助记符 → x86 条件码；未知返回 -1。 */
export function asm_condition_code(mnemonic: string): int {
    if mnemonic == "je" || mnemonic == "jz" {
        return 0x4
    }
    if mnemonic == "jne" || mnemonic == "jnz" {
        return 0x5
    }
    if mnemonic == "jl" || mnemonic == "jnge" {
        return 0xC
    }
    if mnemonic == "jge" || mnemonic == "jnl" {
        return 0xD
    }
    if mnemonic == "jle" || mnemonic == "jng" {
        return 0xE
    }
    if mnemonic == "jg" || mnemonic == "jnle" {
        return 0xF
    }
    if mnemonic == "jb" || mnemonic == "jc" || mnemonic == "jnae" {
        return 0x2
    }
    if mnemonic == "jae" || mnemonic == "jnb" || mnemonic == "jnc" {
        return 0x3
    }
    if mnemonic == "jbe" || mnemonic == "jna" {
        return 0x6
    }
    if mnemonic == "ja" || mnemonic == "jnbe" {
        return 0x7
    }
    if mnemonic == "js" {
        return 0x8
    }
    if mnemonic == "jns" {
        return 0x9
    }
    if mnemonic == "jp" || mnemonic == "jpe" {
        return 0xA
    }
    if mnemonic == "jnp" || mnemonic == "jpo" {
        return 0xB
    }
    if mnemonic == "jo" {
        return 0x0
    }
    if mnemonic == "jno" {
        return 0x1
    }
    return -1
}

/* sete / setne / setl ... → 条件码（复用跳转表，把 set 换成 j 再查）。 */
export function asm_set_condition_code(mnemonic: string): int {
    if mnemonic.length < 4 {
        return -1
    }
    if mnemonic.substring(0, 3) != "set" {
        return -1
    }
    return asm_condition_code("j" + mnemonic.substring(3, mnemonic.length - 3))
}

/* -------------------------------------------------------------- 内存操作数 */

/* [base+disp] / [base] / [rip+符号] / [符号] 的解析结果。 */
export class AsmMemory {
    /* 基址寄存器编号；-1 表示没有基址（符号地址走 rip 相对） */
    var baseReg: int = -1
    var disp: int = 0
    var symbol: string = ""
    var valid: bool = false
}

export function asm_parse_memory(text: string): AsmMemory {
    var memory = new AsmMemory()
    var inner = asm_trim(text)
    if inner.length >= 2 && inner.charCodeAt(0) == '[' {
        inner = asm_trim(inner.substring(1, inner.length - 2))
    }
    if inner.length == 0 {
        return memory
    }
    /* 找第一个 +/-（从第二个字符开始，允许符号名里带下划线数字但不带 +/-） */
    var sign_index = -1
    var index = 1
    while index < inner.length {
        var code = inner.charCodeAt(index)
        if code == '+' || code == '-' {
            sign_index = index
            break
        }
        index += 1
    }
    var base_text = inner
    var offset_text = ""
    if sign_index >= 0 {
        base_text = asm_trim(inner.substring(0, sign_index))
        offset_text = asm_trim(inner.substring(sign_index, inner.length - sign_index))
    }
    var base_register = asm_register_number(base_text)
    if base_register >= 0 {
        memory.baseReg = base_register
        if offset_text.length > 0 {
            var sign_code = offset_text.charCodeAt(0)
            var magnitude_text = offset_text
            if sign_code == '+' || sign_code == '-' {
                magnitude_text = asm_trim(offset_text.substring(1, offset_text.length - 1))
            }
            if !asm_is_number(magnitude_text) {
                return memory
            }
            var magnitude = asm_number(magnitude_text)
            if sign_code == '-' {
                magnitude = 0 - magnitude
            }
            memory.disp = magnitude
        }
        memory.valid = true
        return memory
    }
    /* 不是寄存器：要么 [rip+符号]，要么 [符号] */
    var symbol_text = base_text
    if base_text == "rip" {
        symbol_text = offset_text
    }
    if symbol_text.length > 0 {
        var head = symbol_text.charCodeAt(0)
        if head == '+' || head == '-' {
            symbol_text = asm_trim(symbol_text.substring(1, symbol_text.length - 1))
        }
    }
    if symbol_text.length == 0 {
        return memory
    }
    memory.symbol = symbol_text
    memory.valid = true
    return memory
}

/* -------------------------------------------------------------- 汇编器 */

export class AssemblyAssembler {
    var context: SemanticContext
    var sourcePath: string
    var text: string
    /* 代码镜像容器：复用 X64CodeGenerator 的字节缓冲 / 符号表 / 数据段 */
    var image: X64CodeGenerator
    var encoder: X64Encoder
    /* SIMD 指令（MMX / SSE / AVX / FMA）的编码表，第一次遇到时才构建 */
    var simd: SimdAssembler
    var errors: int = 0
    var currentSection: int = 0
    /* 符号 → 所在段（0=.text 1=.rodata 2=.data），用于重定位种类判定 */
    var symbolSections: Map<string, int> = new Map<string, int>()
    /* .data 段里正在等待标量初值的标签 */
    var pendingDataLabel: string = ""

    init(context: SemanticContext, source_path: string, text: string,
         image: X64CodeGenerator) {
        this.context = context
        this.sourcePath = source_path
        this.text = text
        this.image = image
        this.encoder = image.encoder
        this.simd = nil
        this.errors = 0
        this.currentSection = 0
        this.symbolSections = new Map<string, int>()
        this.pendingDataLabel = ""
    }

    /* 汇编入口：成功返回 true。 */
    assemble(): bool {
        var lines = this.text.split("\n")
        /* 源码文本已经切成行，原文立刻丢掉（大文件时能省一份完整副本） */
        this.text = ""
        var line_index = 0
        while line_index < lines.length {
            var raw = lines[line_index]
            line_index += 1
            var line = asm_trim(asm_strip_comment(raw))
            if line.length == 0 {
                continue
            }
            /* 标签（可与语句同行：`loop: dec rcx`） */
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
        this.verifyLabels()
        /* 行文本与符号段表都只服务本次汇编，结尾立刻释放（releaseAll 才真正减引用） */
        lines.releaseAll()
        this.symbolSections.releaseAll()
        return this.errors == 0
    }

    /* ------------------------------------------------ 错误与基础发射 */

    fail(message: string, line_number: int) {
        this.errors += 1
        this.context.bag.error(this.sourcePath, line_number, 0, "A0001", message)
    }

    emitTextByte(value: int) {
        this.image.emitter.emitByte(value & 255)
    }

    /* 往当前数据段写一个字节（.data 段不支持字节串）。 */
    emitDataByte(value: int, line_number: int) {
        if this.currentSection == 1 {
            this.image.dataEmitter.emitByte(value & 255)
            return
        }
        if this.currentSection == 0 {
            this.image.emitter.emitByte(value & 255)
            return
        }
        this.fail("汇编：.data 段只支持标量初值（字节串请放 .rodata）", line_number)
    }

    /* ------------------------------------------------ 符号与标签 */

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
            var offset = this.image.emitter.position()
            this.image.emitter.bindLabel(name)
            /* .L 开头视为局部标签：只用于跳转，不导出成符号 */
            if name.substring(0, 2) != ".L" && !this.image.functionOffsets.has(name) {
                this.image.functionOffsets.set(name, offset)
            }
        } else if this.currentSection == 1 {
            this.image.dataEmitter.bindLabel(name)
        } else {
            this.pendingDataLabel = name
            if !this.image.globalInitials.has(name) {
                this.image.globalInitials.set(name, 0)
            }
        }
        this.symbolSections.set(name, this.currentSection)
    }

    /* 汇编结束后检查跳转标签是否都有定义（否则 rel32 会停在 0）。 */
    verifyLabels() {
        for fixup in this.image.emitter.fixups {
            if fixup.kind != FixupKind.FkLabel {
                continue
            }
            if !this.image.emitter.hasLabel(fixup.name) {
                this.fail("汇编：未定义的标签 '" + fixup.name + "'", 0)
            }
        }
    }

    /* 符号的重定位种类：按它定义在哪个段决定。 */
    fixupKindOf(name: string): int {
        if this.symbolSections.has(name) {
            var section = this.symbolSections[name]
            if section == 1 {
                return FixupKind.FkData
            }
            if section == 2 {
                return FixupKind.FkGlobal
            }
            return FixupKind.FkFunction
        }
        return FixupKind.FkExternal
    }

    /* ------------------------------------------------ 指令与寻址 */

    /* mov 寄存器, [rip+符号] */
    emitRipMemLoad(register: int, kind: int, name: string) {
        this.encoder.emitRex(1, register, 0)
        this.encoder.emitByte(0x8B)
        this.encoder.emitModRm(0, register, 5)
        this.image.emitter.addFixup(kind, name)
    }

    /* mov [rip+符号], 寄存器 */
    emitRipMemStore(register: int, kind: int, name: string) {
        this.encoder.emitRex(1, register, 0)
        this.encoder.emitByte(0x89)
        this.encoder.emitModRm(0, register, 5)
        this.image.emitter.addFixup(kind, name)
    }

    /* lea 寄存器, [rip+符号] */
    emitRipLea(register: int, kind: int, name: string) {
        this.encoder.emitRex(1, register, 0)
        this.encoder.emitByte(0x8D)
        this.encoder.emitModRm(0, register, 5)
        this.image.emitter.addFixup(kind, name)
    }

    emitMemoryLoad(register: int, text: string, line_number: int) {
        var memory = asm_parse_memory(text)
        if !memory.valid {
            this.fail("汇编：无法解析内存操作数 '" + text + "'", line_number)
            return
        }
        if memory.symbol.length > 0 {
            this.emitRipMemLoad(register, this.fixupKindOf(memory.symbol), memory.symbol)
            return
        }
        if memory.baseReg == REG_RBP {
            this.encoder.loadRegFromStack(register, memory.disp)
            return
        }
        this.encoder.loadRegFromRegDisp(register, memory.baseReg, memory.disp)
    }

    emitMemoryStore(register: int, text: string, line_number: int) {
        var memory = asm_parse_memory(text)
        if !memory.valid {
            this.fail("汇编：无法解析内存操作数 '" + text + "'", line_number)
            return
        }
        if memory.symbol.length > 0 {
            this.emitRipMemStore(register, this.fixupKindOf(memory.symbol), memory.symbol)
            return
        }
        if memory.baseReg == REG_RBP {
            this.encoder.storeRegToStack(memory.disp, register)
            return
        }
        this.encoder.storeRegToRegDisp(memory.baseReg, register, memory.disp)
    }

    /* ------------------------------------------------ 指令分发 */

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
        /* ---- 无操作数指令 ---- */
        if mnemonic == "nop" {
            this.encoder.emitByte(0x90)
            return
        }
        if mnemonic == "ret" {
            this.encoder.ret()
            return
        }
        if mnemonic == "leave" {
            this.encoder.leave()
            return
        }
        if mnemonic == "syscall" {
            this.encoder.emitByte(0x0F)
            this.encoder.emitByte(0x05)
            return
        }
        if mnemonic == "int3" {
            this.encoder.emitByte(0xCC)
            return
        }
        if mnemonic == "cqo" {
            this.encoder.emitByte(0x48)
            this.encoder.emitByte(0x99)
            return
        }
        /* ---- 栈与跳转 ---- */
        if mnemonic == "push" {
            this.emitSingleRegister(mnemonic, operands, line_number, true)
            return
        }
        if mnemonic == "pop" {
            this.emitSingleRegister(mnemonic, operands, line_number, false)
            return
        }
        if mnemonic == "call" {
            this.emitCall(operands, line_number)
            return
        }
        if mnemonic == "jmp" {
            if operands.length != 1 {
                this.fail("汇编：jmp 需要一个标签", line_number)
                return
            }
            this.encoder.jmp(operands[0])
            return
        }
        var condition = asm_condition_code(mnemonic)
        if condition >= 0 {
            if operands.length != 1 {
                this.fail("汇编：" + mnemonic + " 需要一个标签", line_number)
                return
            }
            this.encoder.jcc(condition, operands[0])
            return
        }
        var set_condition = asm_set_condition_code(mnemonic)
        if set_condition >= 0 {
            if operands.length != 1 || asm_register_number(operands[0]) < 0 {
                this.fail("汇编：" + mnemonic + " 需要一个寄存器", line_number)
                return
            }
            this.encoder.setcc(set_condition, asm_register_number(operands[0]))
            return
        }
        /* ---- 数据传送 ---- */
        if mnemonic == "mov" {
            this.emitMov(operands, line_number)
            return
        }
        if mnemonic == "lea" {
            this.emitLea(operands, line_number)
            return
        }
        if mnemonic == "movzx" {
            this.emitMovzx(operands, line_number)
            return
        }
        /* ---- 算术 / 逻辑 ---- */
        if mnemonic == "add" || mnemonic == "sub" || mnemonic == "and" ||
           mnemonic == "cmp" {
            this.emitArithImmediate(mnemonic, operands, line_number)
            return
        }
        if mnemonic == "imul" {
            this.emitBinaryRegister(mnemonic, operands, line_number)
            return
        }
        if mnemonic == "test" {
            this.emitTest(operands, line_number)
            return
        }
        if mnemonic == "neg" || mnemonic == "not" || mnemonic == "idiv" {
            if operands.length != 1 || asm_register_number(operands[0]) < 0 {
                this.fail("汇编：" + mnemonic + " 需要一个寄存器", line_number)
                return
            }
            var register = asm_register_number(operands[0])
            if mnemonic == "neg" {
                this.encoder.negReg(register)
            } else if mnemonic == "not" {
                this.encoder.notReg(register)
            } else {
                this.encoder.divReg(register, false)
            }
            return
        }
        if mnemonic == "shl" || mnemonic == "sar" || mnemonic == "shr" ||
           mnemonic == "rol" || mnemonic == "ror" || mnemonic == "rcl" ||
           mnemonic == "rcr" {
            this.emitShift(mnemonic, operands, line_number)
            return
        }
        if this.emitExtended(mnemonic, operands, line_number) {
            return
        }
        /* MMX / SSE / AVX / FMA：交给 SIMD 编码表 */
        if this.simdInstruction(mnemonic, operands, line_number) {
            return
        }
        this.fail("汇编：暂不支持的指令 '" + mnemonic + "'", line_number)
    }

    /* SIMD 指令分发（表在首次用到时才构建，纯整数汇编不付这个代价） */
    simdInstruction(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if this.simd == nil {
            this.simd = new SimdAssembler(this)
        }
        return this.simd.assemble(mnemonic, operands, line_number)
    }

    /* 取 ALU 指令的 r/m,r 操作码与 /digit（只覆盖 64 位形式） */
    aluOpcode(mnemonic: string): int {
        if mnemonic == "add" {
            return 0x01
        }
        if mnemonic == "or" {
            return 0x09
        }
        if mnemonic == "adc" {
            return 0x11
        }
        if mnemonic == "sbb" {
            return 0x19
        }
        if mnemonic == "and" {
            return 0x21
        }
        if mnemonic == "sub" {
            return 0x29
        }
        if mnemonic == "xor" {
            return 0x31
        }
        if mnemonic == "cmp" {
            return 0x39
        }
        return -1
    }

    aluDigit(mnemonic: string): int {
        if mnemonic == "add" {
            return 0
        }
        if mnemonic == "or" {
            return 1
        }
        if mnemonic == "adc" {
            return 2
        }
        if mnemonic == "sbb" {
            return 3
        }
        if mnemonic == "and" {
            return 4
        }
        if mnemonic == "sub" {
            return 5
        }
        if mnemonic == "xor" {
            return 6
        }
        return 7
    }

    /* 补齐 x64 整数指令集里原来缺的那一批（拆成几个小方法，
     * 避免单个函数太大触发 v1 的临时槽上限）。返回 true 表示已处理。 */
    emitExtended(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if this.aluOpcode(mnemonic) >= 0 {
            return this.emitExtAlu(mnemonic, operands, line_number)
        }
        if this.emitExtUnary(mnemonic, operands, line_number) {
            return true
        }
        if (mnemonic == "movsx" || mnemonic == "movsxd") {
            return this.emitExtMovsx(mnemonic, operands, line_number)
        }
        if mnemonic.length > 4 && mnemonic.substring(0, 4) == "cmov" {
            return this.emitExtCmov(mnemonic, operands, line_number)
        }
        return this.emitExtBit(mnemonic, operands, line_number)
    }

    /* 通用 ALU：reg,reg / reg,imm32 */
    emitExtAlu(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
            return true
        }
        var left = asm_register_number(operands[0])
        if left < 0 {
            this.fail("汇编：" + mnemonic + " 的目标必须是寄存器", line_number)
            return true
        }
        var right = asm_register_number(operands[1])
        if right >= 0 {
            this.encoder.emitRex(1, right, left)
            this.encoder.emitByte(this.aluOpcode(mnemonic))
            this.encoder.emitModRm(3, right, left)
            return true
        }
        if !asm_is_number(operands[1]) {
            this.fail("汇编：" + mnemonic + " 的源操作数无法解析", line_number)
            return true
        }
        this.encoder.emitRex(1, 0, left)
        this.encoder.emitByte(0x81)
        this.encoder.emitModRm(3, this.aluDigit(mnemonic), left)
        this.image.emitter.emitInt32(asm_number(operands[1]))
        return true
    }

    /* 单操作数：inc dec mul imul div idiv neg not（imul 也支持两寄存器） */
    emitExtUnary(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var known = mnemonic == "inc" || mnemonic == "dec" || mnemonic == "mul" ||
                    mnemonic == "imul" || mnemonic == "div" || mnemonic == "idiv" ||
                    mnemonic == "neg" || mnemonic == "not"
        if !known {
            return false
        }
        if operands.length == 2 {
            if mnemonic == "imul" {
                var dst_pair = asm_register_number(operands[0])
                var src_pair = asm_register_number(operands[1])
                if dst_pair >= 0 && src_pair >= 0 {
                    this.encoder.emitRex(1, dst_pair, src_pair)
                    this.encoder.emitByte(0x0F)
                    this.encoder.emitByte(0xAF)
                    this.encoder.emitModRm(3, dst_pair, src_pair)
                    return true
                }
            }
            this.fail("汇编：" + mnemonic + " 的操作数格式错误", line_number)
            return true
        }
        if operands.length != 1 {
            this.fail("汇编：" + mnemonic + " 需要一个寄存器", line_number)
            return true
        }
        var register = asm_register_number(operands[0])
        if register < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
            return true
        }
        var digit = 2
        var opcode = 0xF7
        if mnemonic == "inc" {
            opcode = 0xFF
            digit = 0
        } else if mnemonic == "dec" {
            opcode = 0xFF
            digit = 1
        } else if mnemonic == "mul" {
            digit = 4
        } else if mnemonic == "imul" {
            digit = 5
        } else if mnemonic == "div" {
            digit = 6
        } else if mnemonic == "idiv" {
            digit = 7
        } else if mnemonic == "neg" {
            digit = 3
        }
        this.encoder.emitRex(1, 0, register)
        this.encoder.emitByte(opcode)
        this.encoder.emitModRm(3, digit, register)
        return true
    }

    /* movsx / movsxd */
    emitExtMovsx(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
            return true
        }
        var dst = asm_register_number(operands[0])
        var src = asm_register_number(operands[1])
        if dst < 0 || src < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
            return true
        }
        this.encoder.emitRex(1, dst, src)
        if mnemonic == "movsxd" {
            this.encoder.emitByte(0x63)
            this.encoder.emitModRm(3, dst, src)
            return true
        }
        this.encoder.emitByte(0x0F)
        this.encoder.emitByte(0xBF)
        this.encoder.emitModRm(3, dst, src)
        return true
    }

    /* cmovcc */
    emitExtCmov(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var condition_name = mnemonic.substring(4, mnemonic.length - 4)
        var condition = asm_set_condition_code("set" + condition_name)
        if condition < 0 {
            this.fail("汇编：cmov 的条件码无效", line_number)
            return true
        }
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
            return true
        }
        var dst = asm_register_number(operands[0])
        var src = asm_register_number(operands[1])
        if dst < 0 || src < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
            return true
        }
        this.encoder.emitRex(1, dst, src)
        this.encoder.emitByte(0x0F)
        this.encoder.emitByte(0x40 | condition)
        this.encoder.emitModRm(3, dst, src)
        return true
    }

    /* bt 族 / bswap / xchg */
    emitExtBit(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if mnemonic == "bt" || mnemonic == "bts" || mnemonic == "btr" ||
           mnemonic == "btc" {
            if operands.length != 2 {
                this.fail("汇编：" + mnemonic + " 需要两个寄存器操作数", line_number)
                return true
            }
            var left = asm_register_number(operands[0])
            var right = asm_register_number(operands[1])
            if left < 0 || right < 0 {
                this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
                return true
            }
            var opcode = 0xA3
            if mnemonic == "bts" {
                opcode = 0xAB
            } else if mnemonic == "btr" {
                opcode = 0xB3
            } else if mnemonic == "btc" {
                opcode = 0xBB
            }
            this.encoder.emitRex(1, right, left)
            this.encoder.emitByte(0x0F)
            this.encoder.emitByte(opcode)
            this.encoder.emitModRm(3, right, left)
            return true
        }
        if mnemonic == "bswap" {
            if operands.length != 1 {
                this.fail("汇编：bswap 需要一个寄存器", line_number)
                return true
            }
            var register = asm_register_number(operands[0])
            if register < 0 {
                this.fail("汇编：bswap 的操作数必须是寄存器", line_number)
                return true
            }
            this.encoder.emitRex(1, 0, register)
            this.encoder.emitByte(0x0F)
            this.encoder.emitByte(0xC8 + register)
            return true
        }
        if mnemonic == "xchg" {
            if operands.length != 2 {
                this.fail("汇编：xchg 需要两个寄存器", line_number)
                return true
            }
            var left = asm_register_number(operands[0])
            var right = asm_register_number(operands[1])
            if left < 0 || right < 0 {
                this.fail("汇编：xchg 的操作数必须是寄存器", line_number)
                return true
            }
            this.encoder.emitRex(1, right, left)
            this.encoder.emitByte(0x87)
            this.encoder.emitModRm(3, right, left)
            return true
        }
        return false
    }

    emitSingleRegister(mnemonic: string, operands: Vector<string>, line_number: int,
                       is_push: bool) {
        if operands.length != 1 {
            this.fail("汇编：" + mnemonic + " 需要一个寄存器", line_number)
            return
        }
        var register = asm_register_number(operands[0])
        if register < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
            return
        }
        if is_push {
            this.encoder.pushReg(register)
        } else {
            this.encoder.popReg(register)
        }
    }

    emitCall(operands: Vector<string>, line_number: int) {
        if operands.length != 1 {
            this.fail("汇编：call 需要一个操作数", line_number)
            return
        }
        var target = operands[0]
        var register = asm_register_number(target)
        if register >= 0 {
            this.encoder.callReg(register)
            return
        }
        if target.charCodeAt(0) == '[' {
            var memory = asm_parse_memory(target)
            if !memory.valid || memory.symbol.length == 0 {
                this.fail("汇编：call 的内存操作数只支持 [rip+符号] / [寄存器]", line_number)
                return
            }
            /* call qword ptr [rip+符号]：间接调用，位移指向符号本身 */
            this.encoder.emitByte(0xFF)
            this.encoder.emitModRm(0, 2, 5)
            this.image.emitter.addFixup(this.fixupKindOf(memory.symbol), memory.symbol)
            return
        }
        /* 直接调用：本文件有定义 → 函数符号；否则交给链接器 */
        var kind = FixupKind.FkExternal
        if this.symbolSections.has(target) {
            kind = FixupKind.FkFunction
        }
        this.encoder.emitByte(0xE8)
        this.image.emitter.addFixup(kind, target)
    }

    emitMov(operands: Vector<string>, line_number: int) {
        if operands.length != 2 {
            this.fail("汇编：mov 需要两个操作数", line_number)
            return
        }
        var destination = operands[0]
        var source = operands[1]
        var destination_register = asm_register_number(destination)
        if destination_register >= 0 {
            var source_register = asm_register_number(source)
            if source_register >= 0 {
                this.encoder.movRegReg(destination_register, source_register)
                return
            }
            if source.charCodeAt(0) == '[' {
                this.emitMemoryLoad(destination_register, source, line_number)
                return
            }
            if asm_is_number(source) {
                this.encoder.movRegImm(destination_register, asm_number(source))
                return
            }
            this.fail("汇编：mov 的源操作数无法解析 '" + source +
                      "'（取符号地址请用 lea）", line_number)
            return
        }
        if destination.charCodeAt(0) == '[' {
            var source_register2 = asm_register_number(source)
            if source_register2 < 0 {
                this.fail("汇编：mov 的目标是内存时，源必须是寄存器", line_number)
                return
            }
            this.emitMemoryStore(source_register2, destination, line_number)
            return
        }
        this.fail("汇编：mov 的目标操作数无法解析 '" + destination + "'", line_number)
    }

    emitLea(operands: Vector<string>, line_number: int) {
        if operands.length != 2 {
            this.fail("汇编：lea 需要两个操作数", line_number)
            return
        }
        var register = asm_register_number(operands[0])
        if register < 0 {
            this.fail("汇编：lea 的目标必须是寄存器", line_number)
            return
        }
        var source = operands[1]
        if source.charCodeAt(0) == '[' {
            var memory = asm_parse_memory(source)
            if !memory.valid {
                this.fail("汇编：无法解析地址 '" + source + "'", line_number)
                return
            }
            if memory.symbol.length > 0 {
                this.emitRipLea(register, this.fixupKindOf(memory.symbol), memory.symbol)
                return
            }
            if memory.baseReg == REG_RBP {
                this.encoder.leaStack(register, memory.disp)
                return
            }
            this.encoder.leaRegDisp(register, memory.baseReg, memory.disp)
            return
        }
        /* lea 寄存器, 符号：等价于取符号地址 */
        this.emitRipLea(register, this.fixupKindOf(source), source)
    }

    emitMovzx(operands: Vector<string>, line_number: int) {
        if operands.length != 2 {
            this.fail("汇编：movzx 需要两个操作数", line_number)
            return
        }
        var destination = asm_register_number(operands[0])
        var source = asm_register_number(operands[1])
        if destination < 0 || source < 0 || destination != source {
            this.fail("汇编：movzx 目前只支持同寄存器的 movzx r, r（清高位）", line_number)
            return
        }
        this.encoder.movzxReg8(destination)
    }

    emitArithImmediate(mnemonic: string, operands: Vector<string>, line_number: int) {
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
            return
        }
        var left_register = asm_register_number(operands[0])
        if left_register < 0 {
            this.fail("汇编：" + mnemonic + " 的目标必须是寄存器", line_number)
            return
        }
        var right = operands[1]
        var right_register = asm_register_number(right)
        if right_register >= 0 {
            if mnemonic == "add" {
                this.encoder.addRegReg(left_register, right_register)
            } else if mnemonic == "sub" {
                this.encoder.subRegReg(left_register, right_register)
            } else if mnemonic == "cmp" {
                this.encoder.cmpRegReg(left_register, right_register)
            } else {
                this.encoder.andRegReg(left_register, right_register)
            }
            return
        }
        if !asm_is_number(right) {
            this.fail("汇编：" + mnemonic + " 的源操作数无法解析 '" + right + "'", line_number)
            return
        }
        var value = asm_number(right)
        if mnemonic == "add" {
            this.encoder.addRegImm(left_register, value)
        } else if mnemonic == "sub" {
            this.encoder.subRegImm(left_register, value)
        } else if mnemonic == "cmp" {
            /* cmp reg, imm32：48 81 /7 id（暂无编码器封装，这里就地发射） */
            this.encoder.emitRex(1, 0, left_register)
            this.encoder.emitByte(0x81)
            this.encoder.emitModRm(3, 7, left_register)
            this.image.emitter.emitInt32(value)
        } else {
            this.encoder.andRegImm(left_register, value)
        }
    }

    emitBinaryRegister(mnemonic: string, operands: Vector<string>, line_number: int) {
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个寄存器操作数", line_number)
            return
        }
        var left = asm_register_number(operands[0])
        var right = asm_register_number(operands[1])
        if left < 0 || right < 0 {
            this.fail("汇编：" + mnemonic + " 目前只支持 寄存器, 寄存器", line_number)
            return
        }
        if mnemonic == "imul" {
            this.encoder.imulRegReg(left, right)
        } else if mnemonic == "cmp" {
            this.encoder.cmpRegReg(left, right)
        } else if mnemonic == "or" {
            this.encoder.orRegReg(left, right)
        } else {
            this.encoder.xorRegReg(left, right)
        }
    }

    emitTest(operands: Vector<string>, line_number: int) {
        if operands.length == 1 {
            var only = asm_register_number(operands[0])
            if only < 0 {
                this.fail("汇编：test 的操作数必须是寄存器", line_number)
                return
            }
            this.encoder.testReg(only)
            return
        }
        if operands.length != 2 {
            this.fail("汇编：test 需要一个或两个寄存器操作数", line_number)
            return
        }
        var left = asm_register_number(operands[0])
        var right = asm_register_number(operands[1])
        if left < 0 || right < 0 || left != right {
            this.fail("汇编：test 目前只支持 test r, r（同一个寄存器）", line_number)
            return
        }
        this.encoder.testRegReg(left)
    }


    /* shl/shr/sar/rol/ror/rcl/rcr：移位量可以是立即数或 cl */
    emitShift(mnemonic: string, operands: Vector<string>, line_number: int) {
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
            return
        }
        var register = asm_register_number(operands[0])
        if register < 0 {
            this.fail("汇编：" + mnemonic + " 的目标必须是寄存器", line_number)
            return
        }
        var digit = 4
        if mnemonic == "rol" {
            digit = 0
        } else if mnemonic == "ror" {
            digit = 1
        } else if mnemonic == "rcl" {
            digit = 2
        } else if mnemonic == "rcr" {
            digit = 3
        } else if mnemonic == "shr" {
            digit = 5
        } else if mnemonic == "sar" {
            digit = 7
        }
        var amount = operands[1]
        this.encoder.emitRex(1, 0, register)
        if amount == "cl" {
            this.encoder.emitByte(0xD3)
            this.encoder.emitModRm(3, digit, register)
            return
        }
        if !asm_is_number(amount) {
            this.fail("汇编：" + mnemonic + " 的移位量必须是立即数或 cl", line_number)
            return
        }
        this.encoder.emitByte(0xC1)
        this.encoder.emitModRm(3, digit, register)
        this.encoder.emitByte(asm_number(amount) & 0xFF)
    }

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
        if name == ".data" {
            this.currentSection = 2
            return
        }
        if name == ".rodata" || name == ".rdata" {
            this.currentSection = 1
            return
        }
        if name == ".section" {
            this.directive(rest, line_number)
            return
        }
        if name == ".globl" || name == ".global" || name == ".extern" {
            /* 符号可见性交给目标文件写出器（本汇编器把 .text 标签都导出） */
            return
        }
        if name == ".align" || name == ".p2align" {
            this.emitAlignment(rest, line_number)
            return
        }
        if name == ".zero" || name == ".space" {
            if !asm_is_number(rest) {
                this.fail("汇编：" + name + " 需要字节数", line_number)
                return
            }
            var count = asm_number(rest)
            var index = 0
            while index < count {
                this.emitDataByte(0, line_number)
                index += 1
            }
            return
        }
        if name == ".byte" {
            this.emitDataValues(rest, 1, line_number)
            return
        }
        if name == ".word" {
            this.emitDataValues(rest, 2, line_number)
            return
        }
        if name == ".long" {
            this.emitDataValues(rest, 4, line_number)
            return
        }
        if name == ".quad" {
            this.emitDataValues(rest, 8, line_number)
            return
        }
        if name == ".ascii" {
            this.emitStringLiteral(rest, false, line_number)
            return
        }
        if name == ".asciz" || name == ".string" {
            this.emitStringLiteral(rest, true, line_number)
            return
        }
        this.fail("汇编：暂不支持的伪指令 '" + name + "'", line_number)
    }

    /* 当前段补齐到 alignment 的倍数。 */
    emitAlignment(rest: string, line_number: int) {
        if !asm_is_number(rest) {
            this.fail("汇编：.align 需要对齐字节数", line_number)
            return
        }
        var alignment = asm_number(rest)
        if alignment <= 1 {
            return
        }
        if this.currentSection == 0 {
            while this.image.emitter.position() % alignment != 0 {
                this.image.emitter.emitByte(0)
            }
            return
        }
        if this.currentSection == 1 {
            while this.image.dataEmitter.position() % alignment != 0 {
                this.image.dataEmitter.emitByte(0)
            }
            return
        }
        /* .data 的布局由目标文件写出器按 8 字节槽分配，不需要手工对齐 */
    }

    emitDataValues(rest: string, width: int, line_number: int) {
        var values = asm_split_operands(rest)
        if values.length == 0 {
            this.fail("汇编：数据伪指令缺少操作数", line_number)
            return
        }
        /* .data 段：只支持"标签 + 一个标量初值"（目标文件里每个全局 8 字节） */
        if this.currentSection == 2 {
            if this.pendingDataLabel.length == 0 {
                this.fail("汇编：.data 段的数据前必须有标签", line_number)
                return
            }
            if values.length != 1 || !asm_is_number(values[0]) {
                this.fail("汇编：.data 段只支持单个整数初值", line_number)
                return
            }
            this.image.globalInitials.set(this.pendingDataLabel, asm_number(values[0]))
            return
        }
        for value_text in values {
            if !asm_is_number(value_text) {
                this.fail("汇编：数据伪指令的操作数必须是整数 '" + value_text + "'",
                          line_number)
                return
            }
            var value = asm_number(value_text)
            var byte_index = 0
            while byte_index < width {
                this.emitDataByte((value >> (byte_index * 8)) & 255, line_number)
                byte_index += 1
            }
        }
    }

    emitStringLiteral(rest: string, zero_terminated: bool, line_number: int) {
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
                    this.emitDataByte(10, line_number)        /* \n */
                } else if escaped == 't' {
                    this.emitDataByte(9, line_number)         /* \t */
                } else if escaped == 'r' {
                    this.emitDataByte(13, line_number)        /* \r */
                } else if escaped == '0' {
                    this.emitDataByte(0, line_number)         /* \0 */
                } else {
                    this.emitDataByte(escaped, line_number)   /* \" \\ 等 */
                }
                index += 2
                continue
            }
            this.emitDataByte(code, line_number)
            index += 1
        }
        if zero_terminated {
            this.emitDataByte(0, line_number)
        }
    }
}

/* 找标签结束的冒号（跳过字符串内与方括号内的冒号）。 */
export function asm_find_colon(line: string): int {
    var index = 0
    var depth = 0
    var in_string = false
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
        } else if code == '"' {
            in_string = true
        } else if code == '[' {
            depth += 1
        } else if code == ']' {
            depth -= 1
        } else if code == ':' && depth == 0 {
            /* 冒号前必须是非空名字；伪指令（.byte 等）不会带冒号 */
            if index > 0 {
                return index
            }
            return -1
        }
        index += 1
    }
    return -1
}
