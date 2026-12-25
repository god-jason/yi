// ============================================================================
// compiler / backend —— AArch64（ARM64）手写汇编器
//
// 与 asm_arm.y 同一套骨架：输入 .s，输出 ELF64 可重定位目标文件
// （EM_AARCH64）。代码镜像复用 Arm64CodeGenerator：.text 写 textEmitter，
// .rodata 写 dataEmitter，符号表 / .rela.text 由 Arm64ElfWriter 落盘。
//
// 覆盖范围（AArch64 基础整数指令集主体）：
//   * 数据处理（立即数）：add sub adds subs、and orr eor ands（位掩码立即数）、
//     movz movn movk、adr adrp；
//   * 数据处理（寄存器）：add sub adds subs、adds/subs 带扩展、and orr eor
//     bic orn eon ands、adc sbc adcs sbcs、neg negs ngc、mov mvn；
//   * 乘法除法：mul madd msub mneg、umull smull umaddl smaddl、umulh smulh、
//     udiv sdiv；
//   * 移位：lslv lsrv asrv rorv、lsl/lsr/asr/ror 立即数（UBFM/SBFM/EXTR）、
//     ubfx sbfx ubfiz sbfiz bfi bfxil、clz cls rbit rev rev16 rev32；
//   * 比较与选择：cmp cmn tst、csel csinc csinv csneg cset csetm cinc cinv cneg；
//   * 访存：ldr str ldrb strb ldrh strh ldrsw ldrsb ldrsh
//     （无符号偏移 / 有符号偏移 / 前索引 / 后索引 / 寄存器偏移）、
//     ldp stp（三种索引）、ldr <literal>；
//   * 分支：b bl b.cond cbz cbnz tbz tbnz br blr ret、svc hvc brk hlt nop udf。
//
// 约定：寄存器用官方写法（x0-x30 / w0-w30 / sp / xzr / wzr），
//       立即数带不带 '#' 都可以；注释用 // ; @（'#' 是立即数前缀）。
// ============================================================================

/* 一条待回填的本地分支：kind 决定位域位置与宽度 */
import "backend/x86" { asm_find_colon, asm_is_number, asm_number, asm_split_operands, asm_trim, asm_word_end }
import "semantic" { SemanticContext }

export class A64BranchSite {
    var position: int = 0
    var name: string = ""
    /* 0 = b/bl(imm26)，1 = b.cond/cbz/cbnz(imm19)，2 = tbz/tbnz(imm14)，
     * 3 = adr(imm21) */
    var kind: int = 0

    init(position: int, name: string, kind: int) {
        this.position = position
        this.name = name
        this.kind = kind
    }
}

/* AArch64 寄存器名 → 编号；sp/xzr/wzr 按 31 返回。未知返回 -1 */
export function a64_register(text: string): int {
    var name = asm_trim(text)
    if name.length == 0 {
        return -1
    }
    if name == "sp" || name == "xzr" || name == "wzr" {
        return 31
    }
    if name == "fp" {
        return 29
    }
    if name == "lr" {
        return 30
    }
    var first = name.charCodeAt(0)
    if first != 'x' && first != 'w' {
        return -1
    }
    var digits = name.substring(1, name.length - 1)
    if digits.length == 0 || !asm_is_number(digits) {
        return -1
    }
    var number = asm_number(digits)
    if number < 0 || number > 30 {
        return -1
    }
    return number
}

/* 寄存器是否是 32 位视图（w0 形式） */
export function a64_is32(text: string): bool {
    var name = asm_trim(text)
    if name.length == 0 {
        return false
    }
    var first = name.charCodeAt(0)
    if first == 'w' {
        return true
    }
    if name == "wzr" || name == "wsp" {
        return true
    }
    return false
}

/* 条件码名 → 编码（AArch64 标准编号） */
export function a64_condition(text: string): int {
    var name = asm_trim(text)
    if name == "eq" {
        return 0
    }
    if name == "ne" {
        return 1
    }
    if name == "cs" || name == "hs" {
        return 2
    }
    if name == "cc" || name == "lo" {
        return 3
    }
    if name == "mi" {
        return 4
    }
    if name == "pl" {
        return 5
    }
    if name == "vs" {
        return 6
    }
    if name == "vc" {
        return 7
    }
    if name == "hi" {
        return 8
    }
    if name == "ls" {
        return 9
    }
    if name == "ge" {
        return 10
    }
    if name == "lt" {
        return 11
    }
    if name == "gt" {
        return 12
    }
    if name == "le" {
        return 13
    }
    if name == "al" {
        return 14
    }
    if name == "nv" {
        return 15
    }
    return -1
}

/* 去掉 '#' 前缀的立即数解析；不是数字返回 false */
export function a64_try_immediate(text: string, out_value: Vector<int>): bool {
    var token = asm_trim(text)
    if token.length == 0 {
        return false
    }
    if token.charCodeAt(0) == '#' {
        token = asm_trim(token.substring(1, token.length - 1))
    }
    if !asm_is_number(token) {
        return false
    }
    out_value.push(asm_number(token))
    return true
}

/* 位宽掩码（width 位全 1），width ≤ 64 时安全 */
export function a64_mask(width: int): int {
    if width >= 64 {
        return 0 - 1
    }
    return (1 << width) - 1
}

/* 在 width 位内左旋 */
export function a64_rol(value: int, amount: int, width: int): int {
    var mask = a64_mask(width)
    var v = value & mask
    if amount == 0 {
        return v
    }
    var high = (v << amount) & mask
    var low = (v >> (width - amount)) & mask
    return (high | low) & mask
}

/* 判断是否是"低位连续 ones"（例如 8 位里的 0b00011111） */
export function a64_is_low_ones(value: int, width: int): bool {
    var mask = a64_mask(width)
    var v = value & mask
    if v == 0 {
        return false
    }
    /* v + 1 必须是 2 的幂（即 ones 后面全是 0） */
    var next = v + 1
    if (next & (next - 1)) != 0 {
        return false
    }
    return (next & mask) != 0 || v == mask
}

/* 二进制里 1 的个数 */
export function a64_popcount(value: int): int {
    var v = value
    var count = 0
    while v != 0 {
        count += v & 1
        v = v >> 1
    }
    return count
}

/* 逻辑立即数（and/orr/eor/ands 的 N:immr:imms）编码；不可编码返回 -1。
 * 还原关系：imm = Replicate( ROR( Ones(S+1), R ), esize )，
 * 其中 esize = 2^len，N:NOT(imms) 的最高位给出 len。 */
export function a64_logical_immediate(value: int, is64: bool): int {
    var width = 32
    if is64 {
        width = 64
    }
    var raw = value
    if !is64 {
        raw = value & 0xFFFFFFFF
    }
    var full_mask = a64_mask(width)
    var esize = 2
    while esize <= width {
        var element = raw & a64_mask(esize)
        var replicated = 0
        var shift = 0
        while shift < width {
            replicated = replicated | (element << shift)
            shift += esize
        }
        if (replicated & full_mask) == (raw & full_mask) {
            var len = 0
            var walk = esize
            while walk > 1 {
                walk = walk / 2
                len += 1
            }
            var rot = 0
            while rot < esize {
                var candidate = a64_rol(element, rot, esize)
                if a64_is_low_ones(candidate, esize) {
                    var ones = a64_popcount(candidate & a64_mask(esize))
                    var n = 0
                    if esize == 64 {
                        n = 1
                    }
                    var imms = 0
                    if esize == 64 {
                        imms = (ones - 1) & 0x3F
                    } else {
                        imms = ((~((1 << (len + 1)) - 1)) & 0x3F) |
                               ((ones - 1) & ((1 << len) - 1))
                    }
                    var immr = rot & (esize - 1)
                    return (n << 12) | (immr << 6) | (imms & 0x3F)
                }
                rot += 1
            }
        }
        esize = esize * 2
    }
    return -1
}

/* AArch64 访存地址解析：[Xn] / [Xn, #imm] / [Xn, #imm]! / [Xn], #imm / [Xn, Xm] */
export function a64_parse_address(text: string): A32Address {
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
    var parts = asm_split_operands(inside)
    if parts.length == 0 {
        return result
    }
    var base = a64_register(parts[0])
    if base < 0 {
        return result
    }
    result.base = base
    var offset_text = ""
    if parts.length > 1 {
        offset_text = parts[1]
    }
    if after.length > 0 {
        if after.charCodeAt(0) != ',' {
            return result
        }
        result.preIndexed = false
        offset_text = asm_trim(after.substring(1, after.length - 1))
    }
    if offset_text.length > 0 {
        var vector: Vector<int> = []
        if a64_try_immediate(offset_text, vector) {
            result.offset = vector[0]
            if result.offset < 0 {
                result.add = false
                result.offset = 0 - result.offset
            }
        } else {
            var offset_register = a64_register(arm_trim_operand(offset_text))
            if offset_register < 0 {
                return result
            }
            result.offsetIsRegister = true
            result.offsetReg = offset_register
        }
    }
    result.valid = true
    return result
}

export class Arm64AsmAssembler {
    var context: SemanticContext
    var sourcePath: string
    var text: string
    var image: Arm64CodeGenerator
    var encoder: Arm64Encoder
    var errors: int = 0
    var currentSection: int = 0
    var symbolSections: Map<string, int> = new Map<string, int>()
    var branchSites: Vector<A64BranchSite>

    init(context: SemanticContext, source_path: string, text: string,
         image: Arm64CodeGenerator) {
        this.context = context
        this.sourcePath = source_path
        this.text = text
        this.image = image
        this.encoder = image.encoder
        this.errors = 0
        this.currentSection = 0
        this.symbolSections = new Map<string, int>()
        this.branchSites = []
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
        return this.image.textEmitter.position()
    }

    emitWord(value: int) {
        this.image.textEmitter.emitInt32(value & 0xFFFFFFFF)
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
            this.encoder.bindLabel(name)
            if name.length < 2 || name.substring(0, 2) != ".L" {
                this.image.functionOffsets.set(name, offset)
            }
        } else {
            this.image.dataEmitter.bindLabel(name)
        }
        this.symbolSections.set(name, this.currentSection)
    }

    /* 回填本地分支：位移以"指令"为单位，相对本条指令 */
    resolveSites() {
        for site in this.branchSites {
            var target = this.encoder.labelOffset(site.name)
            if target < 0 {
                this.fail("汇编：未定义的分支标签 '" + site.name + "'", 0)
                continue
            }
            var delta = (target - site.position) / 4
            var word = this.image.textEmitter.buffer.getUint32(site.position)
            if site.kind == 0 {
                word = (word & 0xFC000000) | (delta & 0x3FFFFFF)
            } else if site.kind == 1 {
                word = (word & 0xFF00001F) | ((delta & 0x7FFFF) << 5)
            } else if site.kind == 2 {
                word = (word & 0xFFFFE01F) | ((delta & 0x3FFF) << 5)
            } else {
                /* adr：immlo(30-29) + immhi(23-5)，位移以字节为单位 */
                var byte_delta = target - site.position
                word = (word & 0x1F00001F) | ((byte_delta & 3) << 29) |
                       (((byte_delta >> 2) & 0x7FFFF) << 5)
            }
            this.image.textEmitter.patchInt32(site.position, word)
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
           name == ".type" || name == ".size" || name == ".arch" ||
           name == ".eabi_attribute" || name == ".syntax" {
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
        if name == ".quad" || name == ".8byte" || name == ".xword" {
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
                        this.image.textEmitter.emitByte(0)
                    }
                } else {
                    while this.image.dataEmitter.position() % boundary != 0 {
                        this.image.dataEmitter.emitByte(0)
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
        /* 带点后缀的分支写法：b.eq / b.ne ... */
        var dot = mnemonic.indexOf(".")
        if dot > 0 {
            var head = mnemonic.substring(0, dot)
            var tail = mnemonic.substring(dot + 1, mnemonic.length - dot - 1)
            if head == "b" {
                var condition = a64_condition(tail)
                if condition < 0 {
                    this.fail("汇编：b.条件 的条件码无效", line_number)
                    return
                }
                if operands.length < 1 {
                    this.fail("汇编：b.条件 缺少目标", line_number)
                    return
                }
                var at_cond = this.position()
                this.emitWord(0x54000000 | (condition & 15))
                this.branchSites.push(new A64BranchSite(at_cond, asm_trim(operands[0]), 1))
                return
            }
            this.fail("汇编：未知指令 '" + mnemonic + "'", line_number)
            return
        }
        if this.emitDataProcessing(mnemonic, operands, line_number) {
            return
        }
        if this.emitLoadStore(mnemonic, operands, line_number) {
            return
        }
        if this.emitBranch(mnemonic, operands, line_number) {
            return
        }
        if this.emitSystem(mnemonic, operands, line_number) {
            return
        }
        this.fail("汇编：未知或暂未实现的 AArch64 指令 '" + mnemonic + "'", line_number)
    }

    /* ------------------------------------------------------------ 分支 */

    emitBranch(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if mnemonic == "b" || mnemonic == "bl" {
            if operands.length < 1 {
                this.fail("汇编：" + mnemonic + " 缺少目标", line_number)
                return true
            }
            var target = asm_trim(operands[0])
            if mnemonic == "bl" {
                this.encoder.bl(target)
                return true
            }
            var at = this.position()
            this.emitWord(0x14000000)
            this.branchSites.push(new A64BranchSite(at, target, 0))
            return true
        }
        if mnemonic == "cbz" || mnemonic == "cbnz" {
            if operands.length < 2 {
                this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
                return true
            }
            var rt = a64_register(arm_trim_operand(operands[0]))
            if rt < 0 {
                this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
                return true
            }
            var base_word = 0xB4000000
            if mnemonic == "cbnz" {
                base_word = 0xB5000000
            }
            if !a64_is32(operands[0]) {
                base_word = base_word | 0x80000000
            }
            var at_cbz = this.position()
            this.emitWord(base_word | (rt & 31))
            this.branchSites.push(new A64BranchSite(at_cbz, asm_trim(operands[1]), 1))
            return true
        }
        if mnemonic == "tbz" || mnemonic == "tbnz" {
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            var rt_tb = a64_register(arm_trim_operand(operands[0]))
            var bit_vector: Vector<int> = []
            if rt_tb < 0 || !a64_try_immediate(operands[1], bit_vector) {
                this.fail("汇编：" + mnemonic + " 的操作数格式错误", line_number)
                return true
            }
            var bit = bit_vector[0]
            var base_word = 0x36000000
            if mnemonic == "tbnz" {
                base_word = 0x37000000
            }
            var at_tb = this.position()
            this.emitWord(base_word | ((bit & 0x20) << 26) | ((bit & 31) << 19) | (rt_tb & 31))
            this.branchSites.push(new A64BranchSite(at_tb, asm_trim(operands[2]), 2))
            return true
        }
        if mnemonic == "br" || mnemonic == "blr" || mnemonic == "ret" {
            var rn = 30
            if operands.length > 0 {
                rn = a64_register(arm_trim_operand(operands[0]))
            }
            if mnemonic == "br" {
                this.emitWord(0xD61F0000 | ((rn & 31) << 5))
                return true
            }
            if mnemonic == "blr" {
                this.emitWord(0xD63F0000 | ((rn & 31) << 5))
                return true
            }
            this.emitWord(0xD65F0000 | ((rn & 31) << 5))
            return true
        }
        return false
    }

    /* ------------------------------------------------------------ 系统指令 */

    emitSystem(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if mnemonic == "nop" {
            this.emitWord(0xD503201F)
            return true
        }
        if mnemonic == "svc" || mnemonic == "hvc" || mnemonic == "brk" || mnemonic == "hlt" {
            var vector: Vector<int> = []
            var imm = 0
            if operands.length > 0 && a64_try_immediate(operands[0], vector) {
                imm = vector[0]
            }
            var base_word = 0xD4000001
            if mnemonic == "hvc" {
                base_word = 0xD4000002
            } else if mnemonic == "brk" {
                base_word = 0xD4200000
            } else if mnemonic == "hlt" {
                base_word = 0xD4400000
            }
            this.emitWord(base_word | ((imm & 0xFFFF) << 5))
            return true
        }
        if mnemonic == "udf" {
            var vector_udf: Vector<int> = []
            var imm_udf = 0
            if operands.length > 0 && a64_try_immediate(operands[0], vector_udf) {
                imm_udf = vector_udf[0]
            }
            this.emitWord(0x00000000 | (imm_udf & 0xFFFF))
            return true
        }
        return false
    }

    /* ------------------------------------------------------------ 数据处理 */

    emitDataProcessing(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if mnemonic == "mov" {
            return this.emitMove(operands, line_number)
        }
        if mnemonic == "mvn" {
            return this.emitMvn(operands, line_number)
        }
        if mnemonic == "movz" || mnemonic == "movn" || mnemonic == "movk" {
            return this.emitMoveWide(mnemonic, operands, line_number)
        }
        if mnemonic == "adr" || mnemonic == "adrp" {
            return this.emitAdr(mnemonic, operands, line_number)
        }
        if mnemonic == "cmp" || mnemonic == "cmn" {
            return this.emitCompare(mnemonic, operands, line_number)
        }
        if mnemonic == "tst" {
            return this.emitTest(operands, line_number)
        }
        if mnemonic == "add" || mnemonic == "adds" || mnemonic == "sub" ||
           mnemonic == "subs" || mnemonic == "and" || mnemonic == "ands" ||
           mnemonic == "orr" || mnemonic == "eor" || mnemonic == "bic" ||
           mnemonic == "orn" || mnemonic == "eon" || mnemonic == "adc" ||
           mnemonic == "adcs" || mnemonic == "sbc" || mnemonic == "sbcs" ||
           mnemonic == "neg" || mnemonic == "negs" || mnemonic == "ngc" ||
           mnemonic == "ngcs" {
            return this.emitArithmetic(mnemonic, operands, line_number)
        }
        if mnemonic == "mul" || mnemonic == "madd" || mnemonic == "msub" ||
           mnemonic == "mneg" || mnemonic == "umull" || mnemonic == "smull" ||
           mnemonic == "umaddl" || mnemonic == "smaddl" || mnemonic == "umsub" ||
           mnemonic == "smsub" || mnemonic == "umulh" || mnemonic == "smulh" {
            return this.emitMultiply(mnemonic, operands, line_number)
        }
        if mnemonic == "udiv" || mnemonic == "sdiv" {
            return this.emitDivide(mnemonic, operands, line_number)
        }
        if mnemonic == "lsl" || mnemonic == "lsr" || mnemonic == "asr" ||
           mnemonic == "ror" {
            return this.emitShift(mnemonic, operands, line_number)
        }
        if mnemonic == "ubfx" || mnemonic == "sbfx" || mnemonic == "bfi" ||
           mnemonic == "bfxil" || mnemonic == "ubfiz" || mnemonic == "sbfiz" ||
           mnemonic == "ubfm" || mnemonic == "sbfm" || mnemonic == "bfm" {
            return this.emitBitfield(mnemonic, operands, line_number)
        }
        if mnemonic == "csel" || mnemonic == "csinc" || mnemonic == "csinv" ||
           mnemonic == "csneg" || mnemonic == "cset" || mnemonic == "csetm" ||
           mnemonic == "cinc" || mnemonic == "cinv" || mnemonic == "cneg" {
            return this.emitConditionalSelect(mnemonic, operands, line_number)
        }
        if mnemonic == "clz" || mnemonic == "cls" || mnemonic == "rbit" ||
           mnemonic == "rev" || mnemonic == "rev16" || mnemonic == "rev32" {
            return this.emitUnaryBit(mnemonic, operands, line_number)
        }
        if mnemonic == "extr" {
            return this.emitExtr(operands, line_number)
        }
        return false
    }

    /* mov：立即数（movz/movn）、寄存器（orr rd, xzr, rm）、移位寄存器 */
    emitMove(operands: Vector<string>, line_number: int): bool {
        if operands.length < 2 {
            this.fail("汇编：mov 需要 2 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        if rd < 0 {
            this.fail("汇编：mov 的目标必须是寄存器", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var value_vector: Vector<int> = []
        if a64_try_immediate(operands[1], value_vector) {
            this.emitMoveImmediate(rd, is64, value_vector[0], line_number)
            return true
        }
        var rm = a64_register(arm_trim_operand(operands[1]))
        if rm < 0 {
            this.fail("汇编：mov 的源操作数无法解析", line_number)
            return true
        }
        if operands.length > 2 {
            /* mov x0, x1, lsl #3 → orr x0, xzr, x1, lsl #3 */
            var shift = this.parseShiftOperand(operands, 2, line_number)
            if shift < 0 {
                return true
            }
            var base_word = 0x2A0003E0
            if is64 {
                base_word = 0xAA0003E0
            }
            this.emitWord(base_word | ((rm & 31) << 16) | shift)
            return true
        }
        var mov_word = 0x2A0003E0
        if is64 {
            mov_word = 0xAA0003E0
        }
        /* sp 参与时 MOV 别名是 add rd, sp, #0 */
        if rd == 31 || rm == 31 {
            var add_base = 0x11000000
            if is64 {
                add_base = 0x91000000
            }
            this.emitWord(add_base | ((rm & 31) << 5) | (rd & 31))
            return true
        }
        this.emitWord(mov_word | ((rm & 31) << 16) | (rd & 31))
        return true
    }

    /* mov 立即数：按位数选 movz / movn / movz+movk 组合 */
    emitMoveImmediate(rd: int, is64: bool, value: int, line_number: int) {
        if !is64 {
            value = value & 0xFFFFFFFF
        }
        if value == 0 {
            var zero_base = 0x52800000
            if is64 {
                zero_base = 0xD2800000
            }
            this.emitWord(zero_base | (rd & 31))
            return
        }
        if !is64 {
            /* 32 位：movz + movk 覆盖 16 位半字 */
            var base32 = 0x52800000
            this.emitWord(base32 | (((value >> 0) & 0xFFFF) << 5) | (rd & 31))
            if ((value >> 16) & 0xFFFF) != 0 {
                this.emitWord(0x72800000 | (1 << 21) | (((value >> 16) & 0xFFFF) << 5) |
                              (rd & 31))
            }
            return
        }
        /* 64 位：先试 movz / movn 一条搞定，否则 movz + 逐半字 movk */
        var negative_complement = (0 - value - 1) & 0xFFFFFFFFFFFFFFFF
        if (negative_complement >> 16) == 0 {
            this.emitWord(0x92800000 | ((negative_complement & 0xFFFF) << 5) | (rd & 31))
            return
        }
        var half = 0
        var first = true
        while half < 4 {
            var part = (value >> (16 * half)) & 0xFFFF
            if part != 0 {
                if first {
                    this.emitWord(0xD2800000 | (half << 21) | (part << 5) | (rd & 31))
                    first = false
                } else {
                    this.emitWord(0xF2800000 | (half << 21) | (part << 5) | (rd & 31))
                }
            }
            half += 1
        }
    }

    /* mvn：orn rd, xzr, rm */
    emitMvn(operands: Vector<string>, line_number: int): bool {
        if operands.length < 2 {
            this.fail("汇编：mvn 需要 2 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rm = a64_register(arm_trim_operand(operands[1]))
        if rd < 0 || rm < 0 {
            this.fail("汇编：mvn 的操作数必须是寄存器", line_number)
            return true
        }
        var base_word = 0x2A2003E0
        if !a64_is32(operands[0]) {
            base_word = 0xAA2003E0
        }
        this.emitWord(base_word | ((rm & 31) << 16) | (rd & 31))
        return true
    }

    /* movz / movn / movk：支持 lsl #0/16/32/48 */
    emitMoveWide(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length < 2 {
            this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        if rd < 0 {
            this.fail("汇编：" + mnemonic + " 的目标必须是寄存器", line_number)
            return true
        }
        var vector: Vector<int> = []
        if !a64_try_immediate(operands[1], vector) {
            this.fail("汇编：" + mnemonic + " 需要立即数", line_number)
            return true
        }
        var imm = vector[0]
        if imm < 0 || imm > 0xFFFF {
            this.fail("汇编：" + mnemonic + " 的立即数必须在 0..65535", line_number)
            return true
        }
        var hw = 0
        if operands.length > 2 {
            var shift_text = asm_trim(operands[2])
            var space = asm_word_end(shift_text)
            if space > 0 {
                var kind = shift_text.substring(0, space)
                var amount_text = asm_trim(shift_text.substring(space + 1,
                                                               shift_text.length - space - 1))
                if kind != "lsl" {
                    this.fail("汇编：" + mnemonic + " 只支持 lsl 移位", line_number)
                    return true
                }
                var amount_vector: Vector<int> = []
                if !a64_try_immediate(amount_text, amount_vector) {
                    this.fail("汇编：" + mnemonic + " 的移位量格式错误", line_number)
                    return true
                }
                hw = amount_vector[0] / 16
            }
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        if !is64 && hw > 1 {
            this.fail("汇编：" + mnemonic + " 的 32 位形式只允许 lsl #0/#16", line_number)
            return true
        }
        var base_word = 0x52800000
        if mnemonic == "movn" {
            base_word = 0x12800000
        } else if mnemonic == "movk" {
            base_word = 0x72800000
        }
        if is64 {
            base_word = base_word | 0x80000000
        }
        this.emitWord(base_word | ((hw & 3) << 21) | ((imm & 0xFFFF) << 5) | (rd & 31))
        return true
    }

    /* adr / adrp */
    emitAdr(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length < 2 {
            this.fail("汇编：adr 需要 2 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        if rd < 0 {
            this.fail("汇编：adr 的目标必须是寄存器", line_number)
            return true
        }
        if mnemonic == "adrp" {
            this.fail("汇编：adrp 需要重定位（请用编译器生成的 adrp+add 序列）", line_number)
            return true
        }
        var at = this.position()
        this.emitWord(0x10000000 | (rd & 31))
        this.branchSites.push(new A64BranchSite(at, asm_trim(operands[1]), 3))
        return true
    }

    /* cmp / cmn：SUBS / ADDS xzr, rn, op2 */
    emitCompare(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length < 2 {
            this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
            return true
        }
        var rn = a64_register(arm_trim_operand(operands[0]))
        if rn < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var vector: Vector<int> = []
        var op2_text = a32_join_from(operands, 1)
        if a64_try_immediate(op2_text, vector) {
            var imm = vector[0]
            if imm < 0 || imm > 4095 {
                this.fail("汇编：" + mnemonic + " 的立即数必须在 0..4095", line_number)
                return true
            }
            var base_word = 0xF100001F
            if !is64 {
                base_word = 0x7100001F
            }
            if mnemonic == "cmn" {
                base_word = 0xB100001F
                if !is64 {
                    base_word = 0x3100001F
                }
            }
            this.emitWord(base_word | (imm << 10) | ((rn & 31) << 5))
            return true
        }
        var shift = this.parseShiftOperand(operands, 1, line_number)
        if shift < 0 {
            return true
        }
        var reg_base = 0xEB00001F
        if !is64 {
            reg_base = 0x6B00001F
        }
        if mnemonic == "cmn" {
            reg_base = 0xAB00001F
            if !is64 {
                reg_base = 0x2B00001F
            }
        }
        this.emitWord(reg_base | shift)
        return true
    }

    /* tst：ANDS xzr, rn, op2 */
    emitTest(operands: Vector<string>, line_number: int): bool {
        if operands.length < 2 {
            this.fail("汇编：tst 需要 2 个操作数", line_number)
            return true
        }
        var rn = a64_register(arm_trim_operand(operands[0]))
        if rn < 0 {
            this.fail("汇编：tst 的操作数必须是寄存器", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var vector: Vector<int> = []
        var op2_text = a32_join_from(operands, 1)
        if a64_try_immediate(op2_text, vector) {
            var encoded = a64_logical_immediate(vector[0], is64)
            if encoded < 0 {
                this.fail("汇编：tst 的位掩码立即数无法编码", line_number)
                return true
            }
            var base_word = 0xF200001F
            if !is64 {
                base_word = 0x7200001F
            }
            this.emitWord(base_word | (encoded << 10) | ((rn & 31) << 5))
            return true
        }
        var shift = this.parseShiftOperand(operands, 1, line_number)
        if shift < 0 {
            return true
        }
        var reg_base = 0xEA00001F
        if !is64 {
            reg_base = 0x6A00001F
        }
        this.emitWord(reg_base | shift)
        return true
    }

    /* add/sub/逻辑运算：立即数 / 移位寄存器 / 带进位的加减 */
    emitArithmetic(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var is_unary = mnemonic == "neg" || mnemonic == "negs" ||
                       mnemonic == "ngc" || mnemonic == "ngcs"
        var needed = 3
        if is_unary {
            needed = 2
        }
        if operands.length < needed {
            this.fail("汇编：" + mnemonic + " 操作数不足", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rn = 31
        var op2_index = 2
        if is_unary {
            op2_index = 1
        } else {
            rn = a64_register(arm_trim_operand(operands[1]))
        }
        if rd < 0 || rn < 0 {
            this.fail("汇编：" + mnemonic + " 的目标/源必须是寄存器", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var wide = 0
        if is64 {
            wide = 1
        }
        var op2_text = a32_join_from(operands, op2_index)
        var vector: Vector<int> = []

        /* ---- 加减法（neg/negs 等价于 rn = xzr 的 sub/subs） ---- */
        var is_addsub = mnemonic == "add" || mnemonic == "adds" || mnemonic == "sub" ||
                        mnemonic == "subs" || mnemonic == "neg" || mnemonic == "negs"
        if is_addsub {
            var subtract = mnemonic == "sub" || mnemonic == "subs" ||
                           mnemonic == "neg" || mnemonic == "negs"
            var flags = mnemonic == "adds" || mnemonic == "subs" || mnemonic == "negs"
            if a64_try_immediate(op2_text, vector) {
                var imm = vector[0]
                if imm < 0 || imm > 4095 {
                    this.fail("汇编：" + mnemonic + " 的立即数必须在 0..4095", line_number)
                    return true
                }
                var base_word = 0x11000000 | (wide << 31)
                if subtract {
                    base_word = base_word | 0x40000000
                }
                if flags {
                    base_word = base_word | 0x20000000
                }
                this.emitWord(base_word | (imm << 10) | ((rn & 31) << 5) | (rd & 31))
                return true
            }
            var shift = this.parseShiftOperand(operands, op2_index, line_number)
            if shift < 0 {
                return true
            }
            var reg_base = 0x0B000000 | (wide << 31)
            if subtract {
                reg_base = reg_base | 0x40000000
            }
            if flags {
                reg_base = reg_base | 0x20000000
            }
            this.emitWord(reg_base | ((rn & 31) << 5) | (rd & 31) | shift)
            return true
        }

        /* ---- 进位加减：adc/adcs/sbc/sbcs（ngc/ngcs 是 rn = xzr 的 sbc） ---- */
        if mnemonic == "adc" || mnemonic == "adcs" || mnemonic == "sbc" ||
           mnemonic == "sbcs" || mnemonic == "ngc" || mnemonic == "ngcs" {
            var carry_sub = mnemonic == "sbc" || mnemonic == "sbcs" ||
                            mnemonic == "ngc" || mnemonic == "ngcs"
            var carry_flags = mnemonic == "adcs" || mnemonic == "sbcs" ||
                              mnemonic == "ngcs"
            var carry_base = 0x1A000000 | (wide << 31)
            if carry_sub {
                carry_base = carry_base | 0x40000000
            }
            if carry_flags {
                carry_base = carry_base | 0x20000000
            }
            var carry_shift = this.parseShiftOperand(operands, op2_index, line_number)
            if carry_shift < 0 {
                return true
            }
            this.emitWord(carry_base | ((rn & 31) << 5) | (rd & 31) | carry_shift)
            return true
        }

        /* ---- 逻辑运算：and bic orr orn eor eon ands ---- */
        var opc = 0
        var invert = 0
        if mnemonic == "orr" || mnemonic == "orn" {
            opc = 1
        } else if mnemonic == "eor" || mnemonic == "eon" {
            opc = 2
        } else if mnemonic == "ands" {
            opc = 3
        }
        if mnemonic == "bic" || mnemonic == "orn" || mnemonic == "eon" {
            invert = 1
        }
        if a64_try_immediate(op2_text, vector) {
            if invert != 0 {
                this.fail("汇编：" + mnemonic + " 不支持立即数形式", line_number)
                return true
            }
            var encoded = a64_logical_immediate(vector[0], is64)
            if encoded < 0 {
                this.fail("汇编：" + mnemonic + " 的位掩码立即数无法编码", line_number)
                return true
            }
            var imm_base = 0x12000000 | (wide << 31) | (opc << 29)
            this.emitWord(imm_base | (encoded << 10) | ((rn & 31) << 5) | (rd & 31))
            return true
        }
        var logical_shift = this.parseShiftOperand(operands, op2_index, line_number)
        if logical_shift < 0 {
            return true
        }
        var logical_base = 0x0A000000 | (wide << 31) | (opc << 29) | (invert << 21)
        this.emitWord(logical_base | ((rn & 31) << 5) | (rd & 31) | logical_shift)
        return true
    }

    /* 乘法族 */
    emitMultiply(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var is_long = mnemonic == "umull" || mnemonic == "smull" ||
                      mnemonic == "umaddl" || mnemonic == "smaddl" ||
                      mnemonic == "umsub" || mnemonic == "smsub"
        var is_high = mnemonic == "umulh" || mnemonic == "smulh"
        if is_long {
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            var rd_lo = a64_register(arm_trim_operand(operands[0]))
            var rn_lo = a64_register(arm_trim_operand(operands[1]))
            var rm_lo = a64_register(arm_trim_operand(operands[2]))
            var ra_lo = 31
            if operands.length > 3 {
                ra_lo = a64_register(arm_trim_operand(operands[3]))
            }
            if rd_lo < 0 || rn_lo < 0 || rm_lo < 0 || ra_lo < 0 {
                this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
                return true
            }
            var base_word = 0x9B200000
            if mnemonic == "smull" || mnemonic == "smaddl" || mnemonic == "smsub" {
                base_word = 0x9B200000
            } else {
                base_word = 0x9BA00000
            }
            if mnemonic == "umsub" || mnemonic == "smsub" {
                base_word = base_word | 0x00008000
            }
            this.emitWord(base_word | ((rm_lo & 31) << 16) | ((ra_lo & 31) << 10) |
                          ((rn_lo & 31) << 5) | (rd_lo & 31))
            return true
        }
        if is_high {
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            var rd_hi = a64_register(arm_trim_operand(operands[0]))
            var rn_hi = a64_register(arm_trim_operand(operands[1]))
            var rm_hi = a64_register(arm_trim_operand(operands[2]))
            if rd_hi < 0 || rn_hi < 0 || rm_hi < 0 {
                this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
                return true
            }
            var high_base = 0x9BC00000
            if mnemonic == "smulh" {
                high_base = 0x9B400000
            }
            this.emitWord(high_base | ((rm_hi & 31) << 16) | (15 << 10) |
                          ((rn_hi & 31) << 5) | (rd_hi & 31))
            return true
        }
        if operands.length < 3 {
            this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rn = a64_register(arm_trim_operand(operands[1]))
        var rm = a64_register(arm_trim_operand(operands[2]))
        var ra = 31
        if operands.length > 3 {
            ra = a64_register(arm_trim_operand(operands[3]))
        }
        if rd < 0 || rn < 0 || rm < 0 || ra < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
            return true
        }
        var mul_base = 0x1B000000
        if !a64_is32(operands[0]) {
            mul_base = 0x9B000000
        }
        if mnemonic == "msub" || mnemonic == "mneg" {
            mul_base = mul_base | 0x00008000
        }
        this.emitWord(mul_base | 0x00007C00 | ((rm & 31) << 16) | ((ra & 31) << 10) |
                      ((rn & 31) << 5) | (rd & 31))
        return true
    }

    /* udiv / sdiv */
    emitDivide(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length < 3 {
            this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rn = a64_register(arm_trim_operand(operands[1]))
        var rm = a64_register(arm_trim_operand(operands[2]))
        if rd < 0 || rn < 0 || rm < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
            return true
        }
        var base_word = 0x1AC00800
        if !a64_is32(operands[0]) {
            base_word = 0x9AC00800
        }
        if mnemonic == "sdiv" {
            base_word = base_word | 0x00000400
        }
        this.emitWord(base_word | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31))
        return true
    }

    /* lsl/lsr/asr/ror：立即数用位域指令，寄存器用 LSLV/LSRV/ASRV/RORV */
    emitShift(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length < 3 {
            this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rn = a64_register(arm_trim_operand(operands[1]))
        if rd < 0 || rn < 0 {
            this.fail("汇编：" + mnemonic + " 前两个操作数必须是寄存器", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var width = 32
        if is64 {
            width = 64
        }
        var vector: Vector<int> = []
        if a64_try_immediate(operands[2], vector) {
            var amount = vector[0] % width
            if mnemonic == "lsl" {
                /* LSL #n = UBFM rd, rn, #(-n % width), #(width-1-n) */
                var immr = (width - amount) % width
                var imms = width - 1 - amount
                this.emitWord(this.bitfieldWord(is64, 2, rd, rn, immr, imms))
                return true
            }
            if mnemonic == "lsr" {
                this.emitWord(this.bitfieldWord(is64, 2, rd, rn, amount, width - 1))
                return true
            }
            if mnemonic == "asr" {
                this.emitWord(this.bitfieldWord(is64, 0, rd, rn, amount, width - 1))
                return true
            }
            /* ror #n = EXTR rd, rn, rn, #n */
            var extr_base = 0x13800000
            if is64 {
                extr_base = 0x93C00000
            }
            this.emitWord(extr_base | ((rn & 31) << 16) | ((amount & 63) << 10) |
                          ((rn & 31) << 5) | (rd & 31))
            return true
        }
        var rm = a64_register(arm_trim_operand(operands[2]))
        if rm < 0 {
            this.fail("汇编：" + mnemonic + " 的移位量必须是寄存器或立即数", line_number)
            return true
        }
        var base_word = 0x1AC02000
        if !is64 {
            base_word = 0x1AC02000
        } else {
            base_word = 0x9AC02000
        }
        if mnemonic == "lsr" {
            base_word = base_word | 0x00000800
        } else if mnemonic == "asr" {
            base_word = base_word | 0x00000C00
        } else if mnemonic == "ror" {
            base_word = base_word | 0x00000C00
            base_word = base_word | 0x00000000
            /* RORV 的 opcode 是 0011：bit11-10 = 11，bit 15-12 = opcode */
            base_word = 0x9AC02C00
            if !is64 {
                base_word = 0x1AC02C00
            }
        }
        this.emitWord(base_word | ((rm & 31) << 16) | ((rn & 31) << 5) | (rd & 31))
        return true
    }

    /* UBFM/SBFM/BFM 的编码字（immr/imms 已在调用方换算） */
    bitfieldWord(is64: bool, opc: int, rd: int, rn: int, immr: int, imms: int): int {
        var base_word = 0x13000000
        if is64 {
            base_word = 0x93400000
        }
        /* opc：00 = SBFM，10 = UBFM，01 = BFM */
        var op_bits = 0
        if opc == 2 {
            op_bits = 0x40000000
        } else if opc == 1 {
            op_bits = 0x20000000
        }
        if is64 {
            base_word = 0x93000000 | op_bits
        } else {
            base_word = 0x13000000 | op_bits
        }
        var n = 0
        if is64 {
            n = 1
        }
        return base_word | (n << 22) | ((immr & 63) << 16) | ((imms & 63) << 10) |
               ((rn & 31) << 5) | (rd & 31)
    }

    /* ubfx/sbfx/bfi/bfxil/ubfiz/sbfiz + 原始 ubfm/sbfm/bfm */
    emitBitfield(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length < 4 {
            this.fail("汇编：" + mnemonic + " 需要 4 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rn = a64_register(arm_trim_operand(operands[1]))
        if rd < 0 || rn < 0 {
            this.fail("汇编：" + mnemonic + " 前两个操作数必须是寄存器", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var width = 32
        if is64 {
            width = 64
        }
        var first_vector: Vector<int> = []
        var second_vector: Vector<int> = []
        if !a64_try_immediate(operands[2], first_vector) ||
           !a64_try_immediate(operands[3], second_vector) {
            this.fail("汇编：" + mnemonic + " 的后两个操作数必须是立即数", line_number)
            return true
        }
        var first = first_vector[0]
        var second = second_vector[0]
        var opc = 2
        var immr = first
        var imms = second
        if mnemonic == "ubfx" {
            opc = 2
            immr = first
            imms = first + second - 1
        } else if mnemonic == "sbfx" {
            opc = 0
            immr = first
            imms = first + second - 1
        } else if mnemonic == "bfi" {
            opc = 1
            immr = (width - first) % width
            imms = second - 1
        } else if mnemonic == "bfxil" {
            opc = 1
            immr = first
            imms = first + second - 1
        } else if mnemonic == "ubfiz" {
            opc = 2
            immr = (width - second) % width
            imms = first + second - 1
        } else if mnemonic == "sbfiz" {
            opc = 0
            immr = (width - second) % width
            imms = first + second - 1
        } else if mnemonic == "sbfm" {
            opc = 0
        } else if mnemonic == "bfm" {
            opc = 1
        }
        this.emitWord(this.bitfieldWord(is64, opc, rd, rn, immr, imms))
        return true
    }

    /* csel 族与 cset/cinc/cneg 别名 */
    emitConditionalSelect(mnemonic: string, operands: Vector<string>,
                          line_number: int): bool {
        if mnemonic == "cset" || mnemonic == "csetm" ||
           mnemonic == "cinc" || mnemonic == "cinv" || mnemonic == "cneg" {
            if operands.length < 2 {
                this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
                return true
            }
            var rd_alias = a64_register(arm_trim_operand(operands[0]))
            if rd_alias < 0 {
                this.fail("汇编：" + mnemonic + " 的目标必须是寄存器", line_number)
                return true
            }
            var is64_alias = true
            if a64_is32(operands[0]) {
                is64_alias = false
            }
            var condition_alias = a64_condition(asm_trim(operands[1]))
            if condition_alias < 0 {
                this.fail("汇编：" + mnemonic + " 的条件码无效", line_number)
                return true
            }
            if mnemonic == "cset" || mnemonic == "csetm" {
                /* CSET = CSINC rd, xzr, xzr, invert(cond) */
                var inverted = (condition_alias ^ 1) & 15
                var base_word = 0x1A9F07E0
                if is64_alias {
                    base_word = 0x9A9F07E0
                }
                if mnemonic == "csetm" {
                    base_word = 0x5A9F03E0
                    if is64_alias {
                        base_word = 0xDA9F03E0
                    }
                }
                this.emitWord(base_word | (inverted << 12) | (rd_alias & 31))
                return true
            }
            if operands.length < 3 {
                this.fail("汇编：" + mnemonic + " 需要 3 个操作数", line_number)
                return true
            }
            var rn_alias = a64_register(arm_trim_operand(operands[2]))
            if rn_alias < 0 {
                this.fail("汇编：" + mnemonic + " 的源必须是寄存器", line_number)
                return true
            }
            var inv_cond = (condition_alias ^ 1) & 15
            var alias_base = 0x1A800400
            if is64_alias {
                alias_base = 0x9A800400
            }
            if mnemonic == "cinv" {
                alias_base = 0x5A800000
                if is64_alias {
                    alias_base = 0xDA800000
                }
            } else if mnemonic == "cneg" {
                alias_base = 0x5A800400
                if is64_alias {
                    alias_base = 0xDA800400
                }
            }
            this.emitWord(alias_base | ((rn_alias & 31) << 16) | (inv_cond << 12) |
                          ((rn_alias & 31) << 5) | (rd_alias & 31))
            return true
        }
        if operands.length < 4 {
            this.fail("汇编：" + mnemonic + " 需要 4 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rn = a64_register(arm_trim_operand(operands[1]))
        var rm = a64_register(arm_trim_operand(operands[2]))
        var condition = a64_condition(asm_trim(operands[3]))
        if rd < 0 || rn < 0 || rm < 0 || condition < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数格式错误", line_number)
            return true
        }
        var base_word = 0x1A800000
        if !a64_is32(operands[0]) {
            base_word = 0x9A800000
        }
        var op = 0
        var op2 = 0
        if mnemonic == "csinc" {
            op = 0
            op2 = 1
        } else if mnemonic == "csinv" {
            op = 1
        } else if mnemonic == "csneg" {
            op = 1
            op2 = 1
        }
        this.emitWord(base_word | ((rm & 31) << 16) | (condition << 12) | (op2 << 10) |
                      ((rn & 31) << 5) | (rd & 31) | (op << 30))
        return true
    }

    /* clz/cls/rbit/rev/rev16/rev32 */
    emitUnaryBit(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if operands.length < 2 {
            this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rn = a64_register(arm_trim_operand(operands[1]))
        if rd < 0 || rn < 0 {
            this.fail("汇编：" + mnemonic + " 的操作数必须是寄存器", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var base_word = 0x5AC00000
        if is64 {
            base_word = 0xDAC00000
        }
        if mnemonic == "rbit" {
            base_word = base_word | 0x00002000
        } else if mnemonic == "rev16" {
            base_word = base_word | 0x00000400
        } else if mnemonic == "rev32" {
            if !is64 {
                this.fail("汇编：rev32 只有 64 位形式", line_number)
                return true
            }
            base_word = base_word | 0x00000800
        } else if mnemonic == "rev" {
            if !is64 {
                base_word = base_word | 0x00000800
            }
        } else if mnemonic == "cls" {
            base_word = base_word | 0x00000400 | 0x00000000
            base_word = base_word | 0x00000000
            /* CLS 的 opcode 是 00100，REV 是 00010：两者差在 bit11 */
            base_word = 0x5AC00000 | 0x00001400
            if is64 {
                base_word = 0xDAC00000 | 0x00001400
            }
        }
        this.emitWord(base_word | ((rn & 31) << 5) | (rd & 31))
        return true
    }

    /* extr rd, rn, rm, #lsb */
    emitExtr(operands: Vector<string>, line_number: int): bool {
        if operands.length < 4 {
            this.fail("汇编：extr 需要 4 个操作数", line_number)
            return true
        }
        var rd = a64_register(arm_trim_operand(operands[0]))
        var rn = a64_register(arm_trim_operand(operands[1]))
        var rm = a64_register(arm_trim_operand(operands[2]))
        var vector: Vector<int> = []
        if rd < 0 || rn < 0 || rm < 0 || !a64_try_immediate(operands[3], vector) {
            this.fail("汇编：extr 的操作数格式错误", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var base_word = 0x13800000
        if is64 {
            base_word = 0x93C00000
        }
        this.emitWord(base_word | ((rm & 31) << 16) | ((vector[0] & 63) << 10) |
                      ((rn & 31) << 5) | (rd & 31))
        return true
    }

    /* ------------------------------------------------------------ 访存 */

    /* 访存指令的"无符号偏移"基字 */
    loadStoreBase(mnemonic: string, is64: bool): int {
        if mnemonic == "ldrb" {
            return 0x39400000
        }
        if mnemonic == "strb" {
            return 0x39000000
        }
        if mnemonic == "ldrh" {
            return 0x79400000
        }
        if mnemonic == "strh" {
            return 0x79000000
        }
        if mnemonic == "ldrsw" {
            return 0xB9800000
        }
        if mnemonic == "ldrsb" {
            if is64 {
                return 0x39800000
            }
            return 0x39C00000
        }
        if mnemonic == "ldrsh" {
            if is64 {
                return 0x79800000
            }
            return 0x79C00000
        }
        if mnemonic == "ldr" {
            if is64 {
                return 0xF9400000
            }
            return 0xB9400000
        }
        if is64 {
            return 0xF9000000
        }
        return 0xB9000000
    }

    /* 访问宽度：换算无符号偏移的缩放比例 */
    loadStoreScale(mnemonic: string, is64: bool): int {
        if mnemonic == "ldrb" || mnemonic == "strb" || mnemonic == "ldrsb" {
            return 1
        }
        if mnemonic == "ldrh" || mnemonic == "strh" || mnemonic == "ldrsh" {
            return 2
        }
        if mnemonic == "ldrsw" {
            return 4
        }
        if is64 {
            return 8
        }
        return 4
    }

    emitLoadStore(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if mnemonic == "ldp" || mnemonic == "stp" || mnemonic == "ldpsw" {
            return this.emitLoadStorePair(mnemonic, operands, line_number)
        }
        var known = mnemonic == "ldr" || mnemonic == "str" || mnemonic == "ldrb" ||
                    mnemonic == "strb" || mnemonic == "ldrh" || mnemonic == "strh" ||
                    mnemonic == "ldrsw" || mnemonic == "ldrsb" || mnemonic == "ldrsh"
        if !known {
            return false
        }
        if operands.length < 2 {
            this.fail("汇编：" + mnemonic + " 需要 2 个操作数", line_number)
            return true
        }
        var rt = a64_register(arm_trim_operand(operands[0]))
        if rt < 0 {
            this.fail("汇编：" + mnemonic + " 的目标必须是寄存器", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var target = a32_address_text(operands, 1)
        if target.length > 0 && target.charCodeAt(0) == '=' {
            this.fail("汇编：AArch64 暂不支持 ldr Rd, =expr（请用 adr 或 movz+movk）",
                      line_number)
            return true
        }
        var address = a64_parse_address(target)
        if address.valid {
            return this.emitLoadStoreAddress(mnemonic, rt, is64, address, line_number)
        }
        /* ldr x0, 标签：PC 相对字面量装载（只支持函数内标签） */
        var literal_target = target
        if literal_target.length > 2 && literal_target.charCodeAt(0) == '[' {
            var close = literal_target.indexOf("]")
            if close > 0 {
                literal_target = asm_trim(literal_target.substring(1, close - 1))
            }
        }
        if literal_target.length == 0 || literal_target.charCodeAt(0) == '#' {
            this.fail("汇编：无法解析访存地址 '" + target + "'", line_number)
            return true
        }
        var literal_base = 0x18000000
        if mnemonic == "ldr" {
            if is64 {
                literal_base = 0x58000000
            } else {
                literal_base = 0x18000000
            }
        } else if mnemonic == "ldrsw" {
            literal_base = 0x98000000
        } else {
            this.fail("汇编：" + mnemonic + " 不支持字面量形式", line_number)
            return true
        }
        var at = this.position()
        this.emitWord(literal_base | (rt & 31))
        this.branchSites.push(new A64BranchSite(at, literal_target, 1))
        return true
    }

    /* [Xn] / [Xn, #imm] / [Xn, #imm]! / [Xn], #imm / [Xn, Xm] */
    emitLoadStoreAddress(mnemonic: string, rt: int, is64: bool, address: A32Address,
                         line_number: int): bool {
        var base_word = this.loadStoreBase(mnemonic, is64)
        var scale = this.loadStoreScale(mnemonic, is64)
        var offset = address.offset
        if !address.add {
            offset = 0 - offset
        }
        var rn = address.base & 31
        if address.offsetIsRegister {
            if address.offsetReg < 0 {
                this.fail("汇编：寄存器偏移需要 [Xn, Xm]", line_number)
                return true
            }
            /* 寄存器偏移形式的基字 = 无符号基字 -0x01000000 +0x00200000 +0x6800 */
            var register_word = base_word - 0x01000000 + 0x00200000 + 0x6800
            this.emitWord(register_word | ((address.offsetReg & 31) << 16) | (rn << 5) |
                          (rt & 31))
            return true
        }
        if address.preIndexed && !address.writeBack {
            if offset >= 0 && offset % scale == 0 && offset / scale <= 4095 {
                this.emitWord(base_word | ((offset / scale) << 10) | (rn << 5) | (rt & 31))
                return true
            }
            if offset >= -256 && offset <= 255 {
                var unscaled = base_word - 0x01000000
                this.emitWord(unscaled | ((offset & 0x1FF) << 12) | (rn << 5) | (rt & 31))
                return true
            }
            this.fail("汇编：访存偏移超出范围", line_number)
            return true
        }
        if offset < -256 || offset > 255 {
            this.fail("汇编：前/后索引偏移必须在 -256..255", line_number)
            return true
        }
        var indexed = base_word - 0x01000000
        if address.preIndexed {
            indexed = indexed | 0x00000C00
        } else {
            indexed = indexed | 0x00000400
        }
        this.emitWord(indexed | ((offset & 0x1FF) << 12) | (rn << 5) | (rt & 31))
        return true
    }

    /* ldp / stp / ldpsw：偏移 / 前索引 / 后索引 */
    emitLoadStorePair(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        if (operands.length < 2) {
            this.fail("汇编：" + mnemonic + " 操作数不足", line_number)
            return true
        }
        var rt = a64_register(arm_trim_operand(operands[0]))
        var rt2 = a64_register(arm_trim_operand(operands[1]))
        if rt < 0 || rt2 < 0 {
            this.fail("汇编：" + mnemonic + " 前两个操作数必须是寄存器", line_number)
            return true
        }
        var address = a64_parse_address(a32_address_text(operands, 2))
        if !address.valid || address.offsetIsRegister {
            this.fail("汇编：" + mnemonic + " 需要立即数偏移的地址", line_number)
            return true
        }
        var is64 = true
        if a64_is32(operands[0]) {
            is64 = false
        }
        var offset = address.offset
        if !address.add {
            offset = 0 - offset
        }
        var scale = 4
        if is64 {
            scale = 8
        }
        var base_word = 0xA9400000
        if mnemonic == "stp" {
            base_word = 0xA9000000
        } else if mnemonic == "ldpsw" {
            base_word = 0x69400000
            scale = 4
        } else if !is64 {
            base_word = 0x29400000
        }
        if mnemonic == "stp" && !is64 {
            base_word = 0x29000000
        }
        if !address.preIndexed {
            /* 后索引：STP 0xA8800000 / LDP 0xA8C00000，32 位各减 0x80000000 */
            base_word = base_word - 0x00800000
        } else if address.writeBack {
            /* 前索引：+0x00800000 */
            base_word = base_word + 0x00800000
        }
        if offset % scale != 0 {
            this.fail("汇编：" + mnemonic + " 的偏移必须是访问宽度的整数倍", line_number)
            return true
        }
        var scaled = offset / scale
        if scaled < -64 || scaled > 63 {
            this.fail("汇编：" + mnemonic + " 的偏移超出 7 位", line_number)
            return true
        }
        this.emitWord(base_word | ((scaled & 0x7F) << 15) | ((rt2 & 31) << 10) |
                      ((address.base & 31) << 5) | (rt & 31))
        return true
    }

    /* 解析 "lsl #n" / "lsr #n" / "asr #n" / "ror #n" / "uxtb #n" 形式的操作数
     * 返回可以 OR 进指令字的移位位域；失败返回 -1 */
    parseShiftOperand(operands: Vector<string>, index: int, line_number: int): int {
        var joined = a32_join_from(operands, index)
        var parts = asm_split_operands(joined)
        if parts.length == 0 {
            this.fail("汇编：缺少操作数", line_number)
            return -1
        }
        var rm = a64_register(arm_trim_operand(parts[0]))
        if rm < 0 {
            this.fail("汇编：操作数必须是寄存器", line_number)
            return -1
        }
        var shift_type = 0
        var amount = 0
        var extend = -1
        if parts.length > 1 {
            var shift_text = asm_trim(parts[1])
            var space = asm_word_end(shift_text)
            var kind = shift_text
            var amount_text = ""
            if space > 0 {
                kind = shift_text.substring(0, space)
                amount_text = asm_trim(shift_text.substring(space + 1,
                                                            shift_text.length - space - 1))
            }
            if kind == "lsl" {
                shift_type = 0
            } else if kind == "lsr" {
                shift_type = 1
            } else if kind == "asr" {
                shift_type = 2
            } else if kind == "ror" {
                shift_type = 3
            } else if kind == "uxtb" {
                extend = 0
            } else if kind == "uxth" {
                extend = 1
            } else if kind == "uxtw" {
                extend = 2
            } else if kind == "uxtx" {
                extend = 3
            } else if kind == "sxtb" {
                extend = 4
            } else if kind == "sxth" {
                extend = 5
            } else if kind == "sxtw" {
                extend = 6
            } else if kind == "sxtx" {
                extend = 7
            } else {
                this.fail("汇编：无法识别的移位/扩展后缀 '" + kind + "'", line_number)
                return -1
            }
            if amount_text.length > 0 {
                var vector: Vector<int> = []
                if !a64_try_immediate(amount_text, vector) {
                    this.fail("汇编：移位量必须是立即数", line_number)
                    return -1
                }
                amount = vector[0]
            }
        }
        /* 移位寄存器形式：shift(23-22) + imm6(15-10) + Rm(20-16)；
         * 扩展寄存器形式：opt(15-13) + imm3(12-10) + Rm(20-16) + bit21=1 */
        if extend >= 0 {
            return (extend << 13) | ((amount & 7) << 10) | 0x00200000 | ((rm & 31) << 16)
        }
        return ((shift_type & 3) << 22) | ((amount & 63) << 10) | ((rm & 31) << 16)
    }
}
