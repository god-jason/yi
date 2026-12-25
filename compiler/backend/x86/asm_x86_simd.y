// ============================================================================
// compiler / backend —— 手写汇编里的 x86/x64 SIMD 指令（MMX / SSE / AVX / FMA）
//
// 为什么单独一个文件：
//   asm_assembler.y 里是"整数指令 + 寻址"的分发，SIMD 指令有自己的一套
//   编码规则（强制前缀、三字节操作码、VEX 两/三字节前缀、每条指令的操作数
//   形态不同），混在一起会让两个东西都读不清。这里只负责"助记符 → 字节"，
//   段管理、标签、符号重定位仍然复用 AssemblyAssembler。
//
// 覆盖范围：
//   * MMX：padd/psub/pmul/pack/punpck/pshift/pshufw 等整数指令（0F 前缀）；
//   * SSE / SSE2：浮点算术、比较、转换、movaps/movdqa 等数据搬移；
//   * SSE3 / SSSE3 / SSE4.1 / SSE4.2：hadd/pshufb/ptest/round/pblend/crc32 等；
//   * AVX：上面这些指令的 VEX 编码形式（v 前缀，两操作数与三操作数两种形态，
//     128 位用 xmm、256 位用 ymm，VEX.L 跟着寄存器宽度走）；
//   * FMA3：vfmadd/vfmsub/vfnmadd/vfnmsub 的 132/213/231 三种操作数顺序，
//     ps/pd 靠 VEX.W 区分，ss/sd 靠操作码 +1。
//
// 编码表：每条指令一行（名字 / 操作码映射 / 前缀 / 操作数形态 / 是否带 imm8 /
// 是否有 AVX 形式 / VEX.W）。表在第一次用到 SIMD 时才构建，避免纯整数汇编
// 白白构造几百个对象。
//
// 操作数形态（form）：
//   0 目标向量寄存器在 ModRM.reg，源在 rm（寄存器或内存）
//   1 目标在内存（rm），源向量寄存器在 reg（store 形态）
//   2 ModRM.reg 是固定的分组号（如 psllw 的 /6），rm 是目标，末尾跟 imm8
//   3 目标是通用寄存器（reg），源是向量寄存器（rm）：movmskps / pmovmskb 等
//   4 目标是向量寄存器（reg），源是通用寄存器（rm）：movd / pinsrd 等
//   5 无操作数（emms / vzeroupper）
//   6 目标是通用寄存器（reg），源是通用寄存器或内存（rm）：crc32
// ============================================================================

/* 操作码映射 */
export enum SimdMap: int {
    Simap0F = 0,
    Simap0F38 = 1,
    Simap0F3A = 2
}

/* 强制前缀：VEX 里的 pp 字段与 legacy 前缀一一对应 */
export enum SimdPrefixCode: int {
    SpfxNone = 0,
    Spfx66 = 1,
    SpfxF3 = 2,
    SpfxF2 = 3
}

/* 操作数形态 */
export enum SimdForm: int {
    SformRegRm = 0,
    SformStore = 1,
    SformGroupImm = 2,
    SformToGpr = 3,
    SformFromGpr = 4,
    SformNone = 5,
    SformGprRm = 6
}

/* 一条 SIMD 指令的编码描述 */
export class SimdOp {
    var name: string
    var map: int
    var opcode: int
    /* MMX 形式（mm0-7）的强制前缀 */
    var mmPrefix: int
    /* xmm/ymm 形式的强制前缀，同时也是 VEX 的 pp 字段 */
    var xmmPrefix: int
    /* ModRM.reg 的固定分组号（-1 表示用目标寄存器） */
    var digit: int
    /* 末尾是否跟一个 imm8 */
    var imm: int
    var form: int
    /* 0 没有 AVX 形式 / 1 VEX 两操作数 / 2 VEX 三操作数（多一个 vvvv 源） */
    var vex: int
    /* VEX.W（FMA 的 ps/pd、crc32q 等用） */
    var w: int

    init(name: string, map: int, opcode: int, mm_prefix: int, xmm_prefix: int,
         digit: int, imm: int, form: int, vex: int, w: int) {
        this.name = name
        this.map = map
        this.opcode = opcode
        this.mmPrefix = mm_prefix
        this.xmmPrefix = xmm_prefix
        this.digit = digit
        this.imm = imm
        this.form = form
        this.vex = vex
        this.w = w
    }
}

/* 寄存器名 → 类别：0 不是 SIMD 寄存器，1 = mm0-7，2 = xmm0-15，3 = ymm0-15 */
export function simd_register_class(name: string): int {
    if name == nil {
        return 0
    }
    var length = name.length
    if length < 3 {
        return 0
    }
    /* "mm0".."mm7" */
    if name.charCodeAt(0) == 'm' {
        if name.charCodeAt(1) == 'm' && length == 3 {
            return 1
        }
        return 0
    }
    if length < 4 || name.charCodeAt(1) != 'm' || name.charCodeAt(2) != 'm' {
        return 0
    }
    if name.charCodeAt(0) == 'x' {
        return 2
    }
    if name.charCodeAt(0) == 'y' {
        return 3
    }
    return 0
}

/* SIMD 寄存器名 → 编号（mm0-7 / xmm0-15 / ymm0-15）；未知返回 -1 */
export function simd_register_number(name: string): int {
    var register_class = simd_register_class(name)
    if register_class == 0 {
        return -1
    }
    var start = 2
    if register_class >= 2 {
        start = 3
    }
    if name.length <= start {
        return -1
    }
    var digits = name.substring(start, name.length - start)
    if !asm_is_number(digits) {
        return -1
    }
    return asm_number(digits)
}

/* 操作数是否是内存引用（以 [ 开头） */
export function simd_operand_is_memory(text: string): bool {
    var trimmed = asm_trim(text)
    return trimmed.length > 0 && trimmed.charCodeAt(0) == '['
}

export class SimdAssembler {
    var owner: AssemblyAssembler
    var table: Vector<SimdOp>
    var errors: int

    init(owner: AssemblyAssembler) {
        this.owner = owner
        this.table = []
        this.errors = 0
        this.buildTable()
    }

    fail(message: string, line_number: int) {
        this.errors += 1
        this.owner.fail(message, line_number)
    }

    /* ------------------------------------------------------------ 编码表 */

    addOp(name: string, map: int, opcode: int, mm_prefix: int, xmm_prefix: int,
          digit: int, imm: int, form: int, vex: int, w: int) {
        this.table.push(new SimdOp(name, map, opcode, mm_prefix, xmm_prefix,
                                   digit, imm, form, vex, w))
    }

    /* 整数 SIMD（MMX 无前缀，xmm 形式加 66）：paddb / pand 这类两操作数指令 */
    addInteger(name: string, opcode: int) {
        this.addOp(name, SimdMap.Simap0F, opcode, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 0)
    }

    /* 浮点四件套：ps / pd（66）/ ss（F3）/ sd（F2） */
    addFloat4(name: string, opcode: int, vex: int) {
        this.addOp(name + "ps", SimdMap.Simap0F, opcode, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, vex, 0)
        this.addOp(name + "pd", SimdMap.Simap0F, opcode, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, vex, 0)
        this.addOp(name + "ss", SimdMap.Simap0F, opcode, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, vex, 0)
        this.addOp(name + "sd", SimdMap.Simap0F, opcode, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, vex, 0)
    }

    /* 搬移类：load 形态与 store 形态各一条 */
    buildTable() {
        this.fillInteger()
        this.fillIntegerShift()
        this.fillFloat()
        this.fillFloatConvert()
        this.fillSse3()
        this.fillSsse3()
        this.fillSse41()
        this.fillSse42()
        this.fillAvxOnly()
        this.fillFma()
    }

    /* MMX / SSE2 整数 */
    fillInteger() {
        this.addInteger("paddb", 0xFC)
        this.addInteger("paddw", 0xFD)
        this.addInteger("paddd", 0xFE)
        this.addInteger("paddq", 0xD4)
        this.addInteger("paddsb", 0xEC)
        this.addInteger("paddsw", 0xED)
        this.addInteger("paddusb", 0xDC)
        this.addInteger("paddusw", 0xDD)
        this.addInteger("psubb", 0xF8)
        this.addInteger("psubw", 0xF9)
        this.addInteger("psubd", 0xFA)
        this.addInteger("psubq", 0xFB)
        this.addInteger("psubsb", 0xE8)
        this.addInteger("psubsw", 0xE9)
        this.addInteger("psubusb", 0xD8)
        this.addInteger("psubusw", 0xD9)
        this.addInteger("pmullw", 0xD5)
        this.addInteger("pmulhw", 0xE5)
        this.addInteger("pmulhuw", 0xE4)
        this.addInteger("pmaddwd", 0xF5)
        this.addInteger("pmuludq", 0xF4)
        this.addInteger("psadbw", 0xF6)
        this.addInteger("pand", 0xDB)
        this.addInteger("pandn", 0xDF)
        this.addInteger("por", 0xEB)
        this.addInteger("pxor", 0xEF)
        this.addInteger("pcmpeqb", 0x74)
        this.addInteger("pcmpeqw", 0x75)
        this.addInteger("pcmpeqd", 0x76)
        this.addInteger("pcmpgtb", 0x64)
        this.addInteger("pcmpgtw", 0x65)
        this.addInteger("pcmpgtd", 0x66)
        this.addInteger("packsswb", 0x63)
        this.addInteger("packssdw", 0x6B)
        this.addInteger("packuswb", 0x67)
        this.addInteger("punpcklbw", 0x60)
        this.addInteger("punpcklwd", 0x61)
        this.addInteger("punpckldq", 0x62)
        this.addInteger("punpcklqdq", 0x6C)
        this.addInteger("punpckhbw", 0x68)
        this.addInteger("punpckhwd", 0x69)
        this.addInteger("punpckhdq", 0x6A)
        this.addInteger("punpckhqdq", 0x6D)
        this.addInteger("pmaxsw", 0xEE)
        this.addInteger("pmaxub", 0xDE)
        this.addInteger("pminsw", 0xEA)
        this.addInteger("pminub", 0xDA)
        this.addInteger("pavgb", 0xE0)
        this.addInteger("pavgw", 0xE3)
        this.addInteger("psllw", 0xF1)
        this.addInteger("pslld", 0xF2)
        this.addInteger("psllq", 0xF3)
        this.addInteger("psrlw", 0xD1)
        this.addInteger("psrld", 0xD2)
        this.addInteger("psrlq", 0xD3)
        this.addInteger("psraw", 0xE1)
        this.addInteger("psrad", 0xE2)
        /* 结果落在通用寄存器的掩码提取 */
        this.addOp("pmovmskb", SimdMap.Simap0F, 0xD7, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("movmskps", SimdMap.Simap0F, 0x50, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("movmskpd", SimdMap.Simap0F, 0x50, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformToGpr, 1, 0)
        /* 无操作数 */
        this.addOp("emms", SimdMap.Simap0F, 0x77, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformNone, 0, 0)
    }

    /* 移位 / 洗牌（带 imm8 的形式走分组号） */
    fillIntegerShift() {
        this.addOp("psllw", SimdMap.Simap0F, 0x71, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 6, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("pslld", SimdMap.Simap0F, 0x72, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 6, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("psllq", SimdMap.Simap0F, 0x73, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 6, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("psrlw", SimdMap.Simap0F, 0x71, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 2, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("psrld", SimdMap.Simap0F, 0x72, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 2, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("psrlq", SimdMap.Simap0F, 0x73, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 2, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("psraw", SimdMap.Simap0F, 0x71, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 4, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("psrad", SimdMap.Simap0F, 0x72, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 4, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("pslldq", SimdMap.Simap0F, 0x73, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 7, 1,
                   SimdForm.SformGroupImm, 2, 0)
        this.addOp("psrldq", SimdMap.Simap0F, 0x73, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, 3, 1,
                   SimdForm.SformGroupImm, 2, 0)
        /* pshufw 只有 MMX 形式；pshufd/pshufhw/pshuflw 只有 xmm 形式 */
        this.addOp("pshufw", SimdMap.Simap0F, 0x70, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 1,
                   SimdForm.SformRegRm, 0, 0)
        this.addOp("pshufd", SimdMap.Simap0F, 0x70, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pshufhw", SimdMap.Simap0F, 0x70, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pshuflw", SimdMap.Simap0F, 0x70, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
    }

    /* 浮点搬移 / 算术 / 比较 */
    fillFloat() {
        this.addOp("movups", SimdMap.Simap0F, 0x10, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movups", SimdMap.Simap0F, 0x11, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movaps", SimdMap.Simap0F, 0x28, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movaps", SimdMap.Simap0F, 0x29, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movss", SimdMap.Simap0F, 0x10, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movss", SimdMap.Simap0F, 0x11, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movsd", SimdMap.Simap0F, 0x10, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movsd", SimdMap.Simap0F, 0x11, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movdqa", SimdMap.Simap0F, 0x6F, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movdqa", SimdMap.Simap0F, 0x7F, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movdqu", SimdMap.Simap0F, 0x6F, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movdqu", SimdMap.Simap0F, 0x7F, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movhps", SimdMap.Simap0F, 0x16, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movhps", SimdMap.Simap0F, 0x17, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movlps", SimdMap.Simap0F, 0x12, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movlps", SimdMap.Simap0F, 0x13, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movhpd", SimdMap.Simap0F, 0x16, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movhpd", SimdMap.Simap0F, 0x17, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movlpd", SimdMap.Simap0F, 0x12, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movlpd", SimdMap.Simap0F, 0x13, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movhlps", SimdMap.Simap0F, 0x12, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movlhps", SimdMap.Simap0F, 0x16, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movntps", SimdMap.Simap0F, 0x2B, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movntpd", SimdMap.Simap0F, 0x2B, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movntdq", SimdMap.Simap0F, 0xE7, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformStore, 1, 0)
        this.addOp("movntdqa", SimdMap.Simap0F38, 0x2A, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("lddqu", SimdMap.Simap0F, 0xF0, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addFloat4("add", 0x58, 2)
        this.addFloat4("sub", 0x5C, 2)
        this.addFloat4("mul", 0x59, 2)
        this.addFloat4("div", 0x5E, 2)
        this.addFloat4("max", 0x5F, 2)
        this.addFloat4("min", 0x5D, 2)
        /* sqrt 族：packed 是两操作数，scalar 的 VEX 形式是三操作数 */
        this.addOp("sqrtps", SimdMap.Simap0F, 0x51, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("sqrtpd", SimdMap.Simap0F, 0x51, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("sqrtss", SimdMap.Simap0F, 0x51, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("sqrtsd", SimdMap.Simap0F, 0x51, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        /* 比较：都要 imm8 选比较谓词，VEX 形式是三操作数 */
        this.addOp("cmpps", SimdMap.Simap0F, 0xC2, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("cmppd", SimdMap.Simap0F, 0xC2, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("cmpss", SimdMap.Simap0F, 0xC2, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("cmpsd", SimdMap.Simap0F, 0xC2, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("andps", SimdMap.Simap0F, 0x54, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("andpd", SimdMap.Simap0F, 0x54, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("andnps", SimdMap.Simap0F, 0x55, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("andnpd", SimdMap.Simap0F, 0x55, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("orps", SimdMap.Simap0F, 0x56, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("orpd", SimdMap.Simap0F, 0x56, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("xorps", SimdMap.Simap0F, 0x57, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("xorpd", SimdMap.Simap0F, 0x57, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("unpcklps", SimdMap.Simap0F, 0x14, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("unpckhps", SimdMap.Simap0F, 0x15, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("unpcklpd", SimdMap.Simap0F, 0x14, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("unpckhpd", SimdMap.Simap0F, 0x15, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("shufps", SimdMap.Simap0F, 0xC6, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("shufpd", SimdMap.Simap0F, 0xC6, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("comiss", SimdMap.Simap0F, 0x2F, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("comisd", SimdMap.Simap0F, 0x2F, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("ucomiss", SimdMap.Simap0F, 0x2E, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("ucomisd", SimdMap.Simap0F, 0x2E, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("rsqrtps", SimdMap.Simap0F, 0x52, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("rsqrtss", SimdMap.Simap0F, 0x52, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("rcpps", SimdMap.Simap0F, 0x53, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("rcpss", SimdMap.Simap0F, 0x53, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
    }

    /* 类型转换 */
    fillFloatConvert() {
        this.addOp("cvtsi2ss", SimdMap.Simap0F, 0x2A, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("cvtsi2sd", SimdMap.Simap0F, 0x2A, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("cvttss2si", SimdMap.Simap0F, 0x2C, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("cvttsd2si", SimdMap.Simap0F, 0x2C, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("cvtss2si", SimdMap.Simap0F, 0x2D, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("cvtsd2si", SimdMap.Simap0F, 0x2D, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("cvtps2pd", SimdMap.Simap0F, 0x5A, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("cvtpd2ps", SimdMap.Simap0F, 0x5A, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("cvtss2sd", SimdMap.Simap0F, 0x5A, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("cvtsd2ss", SimdMap.Simap0F, 0x5A, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("cvtps2dq", SimdMap.Simap0F, 0x5B, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("cvttps2dq", SimdMap.Simap0F, 0x5B, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("cvtdq2ps", SimdMap.Simap0F, 0x5B, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("cvtdq2pd", SimdMap.Simap0F, 0xE6, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("cvtpd2dq", SimdMap.Simap0F, 0xE6, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("cvttpd2dq", SimdMap.Simap0F, 0xE6, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
    }

    /* SSE3 */
    fillSse3() {
        this.addOp("addsubps", SimdMap.Simap0F, 0xD0, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("addsubpd", SimdMap.Simap0F, 0xD0, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("haddps", SimdMap.Simap0F, 0x7C, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("haddpd", SimdMap.Simap0F, 0x7C, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("hsubps", SimdMap.Simap0F, 0x7D, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("hsubpd", SimdMap.Simap0F, 0x7D, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("movddup", SimdMap.Simap0F, 0x12, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movshdup", SimdMap.Simap0F, 0x16, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("movsldup", SimdMap.Simap0F, 0x12, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF3, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
    }

    /* SSSE3 */
    fillSsse3() {
        this.addOp("pshufb", SimdMap.Simap0F38, 0x00, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("phaddw", SimdMap.Simap0F38, 0x01, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("phaddd", SimdMap.Simap0F38, 0x02, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("phaddsw", SimdMap.Simap0F38, 0x03, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pmaddubsw", SimdMap.Simap0F38, 0x04, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("phsubw", SimdMap.Simap0F38, 0x05, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("phsubd", SimdMap.Simap0F38, 0x06, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("phsubsw", SimdMap.Simap0F38, 0x07, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("psignb", SimdMap.Simap0F38, 0x08, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("psignw", SimdMap.Simap0F38, 0x09, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("psignd", SimdMap.Simap0F38, 0x0A, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pmulhrsw", SimdMap.Simap0F38, 0x0B, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pabsb", SimdMap.Simap0F38, 0x1C, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pabsw", SimdMap.Simap0F38, 0x1D, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pabsd", SimdMap.Simap0F38, 0x1E, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("palignr", SimdMap.Simap0F3A, 0x0F, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
    }

    /* SSE4.1 */
    fillSse41() {
        this.addOp("pmovsxbw", SimdMap.Simap0F38, 0x20, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovsxbd", SimdMap.Simap0F38, 0x21, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovsxbq", SimdMap.Simap0F38, 0x22, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovsxwd", SimdMap.Simap0F38, 0x23, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovsxwq", SimdMap.Simap0F38, 0x24, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovsxdq", SimdMap.Simap0F38, 0x25, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovzxbw", SimdMap.Simap0F38, 0x30, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovzxbd", SimdMap.Simap0F38, 0x31, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovzxbq", SimdMap.Simap0F38, 0x32, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovzxwd", SimdMap.Simap0F38, 0x33, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovzxwq", SimdMap.Simap0F38, 0x34, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmovzxdq", SimdMap.Simap0F38, 0x35, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pmuldq", SimdMap.Simap0F38, 0x28, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pcmpeqq", SimdMap.Simap0F38, 0x29, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("packusdw", SimdMap.Simap0F38, 0x2B, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pcmpgtq", SimdMap.Simap0F38, 0x37, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pminsb", SimdMap.Simap0F38, 0x38, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pminsd", SimdMap.Simap0F38, 0x39, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pminuw", SimdMap.Simap0F38, 0x3A, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pminud", SimdMap.Simap0F38, 0x3B, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pmaxsb", SimdMap.Simap0F38, 0x3C, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pmaxsd", SimdMap.Simap0F38, 0x3D, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pmaxuw", SimdMap.Simap0F38, 0x3E, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pmaxud", SimdMap.Simap0F38, 0x3F, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pmulld", SimdMap.Simap0F38, 0x40, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("phminposuw", SimdMap.Simap0F38, 0x41, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("ptest", SimdMap.Simap0F38, 0x17, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("roundps", SimdMap.Simap0F3A, 0x08, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("roundpd", SimdMap.Simap0F3A, 0x09, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("roundss", SimdMap.Simap0F3A, 0x0A, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("roundsd", SimdMap.Simap0F3A, 0x0B, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("blendps", SimdMap.Simap0F3A, 0x0C, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("blendpd", SimdMap.Simap0F3A, 0x0D, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pblendw", SimdMap.Simap0F3A, 0x0E, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pextrb", SimdMap.Simap0F3A, 0x14, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("pextrw", SimdMap.Simap0F3A, 0x15, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("pextrd", SimdMap.Simap0F3A, 0x16, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("extractps", SimdMap.Simap0F3A, 0x17, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformToGpr, 1, 0)
        this.addOp("pinsrb", SimdMap.Simap0F3A, 0x20, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformFromGpr, 2, 0)
        this.addOp("insertps", SimdMap.Simap0F3A, 0x21, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pinsrd", SimdMap.Simap0F3A, 0x22, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformFromGpr, 2, 0)
        this.addOp("dpps", SimdMap.Simap0F3A, 0x40, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("dppd", SimdMap.Simap0F3A, 0x41, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("mpsadbw", SimdMap.Simap0F3A, 0x42, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("pclmulqdq", SimdMap.Simap0F3A, 0x44, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
    }

    /* SSE4.2（crc32 的几种宽度分别登记） */
    fillSse42() {
        this.addOp("pcmpestrm", SimdMap.Simap0F38, 0x60, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pcmpestri", SimdMap.Simap0F38, 0x61, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pcmpistrm", SimdMap.Simap0F38, 0x62, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("pcmpistri", SimdMap.Simap0F38, 0x63, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("crc32", SimdMap.Simap0F38, 0xF1, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformGprRm, 0, 0)
        this.addOp("crc32b", SimdMap.Simap0F38, 0xF0, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformGprRm, 0, 0)
        this.addOp("crc32d", SimdMap.Simap0F38, 0xF1, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformGprRm, 0, 0)
        this.addOp("crc32q", SimdMap.Simap0F38, 0xF1, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxF2, -1, 0,
                   SimdForm.SformGprRm, 0, 1)
    }

    /* 只有 AVX 形式才有的指令 */
    fillAvxOnly() {
        this.addOp("vzeroupper", SimdMap.Simap0F, 0x77, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformNone, 1, 0)
        this.addOp("vzeroall", SimdMap.Simap0F, 0x77, SimdPrefixCode.SpfxNone, SimdPrefixCode.SpfxNone, -1, 0,
                   SimdForm.SformNone, 1, 0)
        this.addOp("vtestps", SimdMap.Simap0F, 0x0E, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("vtestpd", SimdMap.Simap0F, 0x0F, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("vpermilps", SimdMap.Simap0F3A, 0x04, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("vpermilpd", SimdMap.Simap0F3A, 0x05, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("vperm2f128", SimdMap.Simap0F3A, 0x06, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("vinsertf128", SimdMap.Simap0F3A, 0x18, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformRegRm, 2, 0)
        this.addOp("vextractf128", SimdMap.Simap0F3A, 0x19, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 1,
                   SimdForm.SformStore, 1, 0)
        this.addOp("vbroadcastss", SimdMap.Simap0F38, 0x18, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("vbroadcastsd", SimdMap.Simap0F38, 0x19, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
        this.addOp("vbroadcastf128", SimdMap.Simap0F38, 0x1A, SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0,
                   SimdForm.SformRegRm, 1, 0)
    }

    /* FMA3：132 / 213 / 231 三种累加顺序，ps/pd 用 VEX.W 区分，ss/sd 用操作码 +1 */
    fillFma() {
        var orders: Vector<string> = []
        orders.push("132")
        orders.push("213")
        orders.push("231")
        var add_bases: Vector<int> = []
        add_bases.push(0x98)
        add_bases.push(0xA8)
        add_bases.push(0xB8)
        var sub_bases: Vector<int> = []
        sub_bases.push(0x9A)
        sub_bases.push(0xAA)
        sub_bases.push(0xBA)
        var nmadd_bases: Vector<int> = []
        nmadd_bases.push(0x9C)
        nmadd_bases.push(0xAC)
        nmadd_bases.push(0xBC)
        var nmsub_bases: Vector<int> = []
        nmsub_bases.push(0x9E)
        nmsub_bases.push(0xAE)
        nmsub_bases.push(0xBE)
        var index = 0
        while index < 3 {
            var order = orders[index]
            var packed_add = add_bases[index]
            var packed_sub = sub_bases[index]
            var packed_nmadd = nmadd_bases[index]
            var packed_nmsub = nmsub_bases[index]
            this.addFmaAdd(order, "vfmadd", packed_add)
            this.addFmaAdd(order, "vfmsub", packed_sub)
            this.addFmaAdd(order, "vfnmadd", packed_nmadd)
            this.addFmaAdd(order, "vfnmsub", packed_nmsub)
            this.addOp("vfmaddsub" + order + "ps", SimdMap.Simap0F38, packed_add - 2,
                       SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 0)
            this.addOp("vfmaddsub" + order + "pd", SimdMap.Simap0F38, packed_add - 2,
                       SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 1)
            this.addOp("vfmsubadd" + order + "ps", SimdMap.Simap0F38, packed_add - 1,
                       SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 0)
            this.addOp("vfmsubadd" + order + "pd", SimdMap.Simap0F38, packed_add - 1,
                       SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 1)
            index += 1
        }
    }

    /* 一族 FMA 的 ps/pd/ss/sd 四条（ss/sd 的操作码是 packed 的 +1） */
    addFmaAdd(order: string, prefix_name: string, packed_opcode: int) {
        this.addOp(prefix_name + order + "ps", SimdMap.Simap0F38, packed_opcode,
                   SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 0)
        this.addOp(prefix_name + order + "pd", SimdMap.Simap0F38, packed_opcode,
                   SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 1)
        this.addOp(prefix_name + order + "ss", SimdMap.Simap0F38, packed_opcode + 1,
                   SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 0)
        this.addOp(prefix_name + order + "sd", SimdMap.Simap0F38, packed_opcode + 1,
                   SimdPrefixCode.SpfxNone, SimdPrefixCode.Spfx66, -1, 0, SimdForm.SformRegRm, 2, 1)
    }

    /* ------------------------------------------------------------ 查表 */

    findOp(name: string): int {
        var index = 0
        while index < this.table.length {
            if this.table[index].name == name {
                return index
            }
            index += 1
        }
        return -1
    }

    /* 同名的另一种形态（store / 立即数分组 / AVX 形式） */
    findVariant(name: string, form: int): int {
        var index = 0
        while index < this.table.length {
            var entry = this.table[index]
            if entry.name == name && entry.form == form {
                return index
            }
            index += 1
        }
        return -1
    }

    /* ------------------------------------------------------------ 入口 */

    /* 尝试编码；不是 SIMD 助记符时返回 false，交给整数指令分发继续判断 */
    assemble(mnemonic: string, operands: Vector<string>, line_number: int): bool {
        var is_vex = false
        if mnemonic.length > 1 && mnemonic.charCodeAt(0) == 'v' {
            is_vex = true
        }
        if mnemonic == "movd" || mnemonic == "movq" || mnemonic == "vmovd" ||
           mnemonic == "vmovq" {
            this.emitMovGpr(mnemonic, operands, line_number)
            return true
        }
        var index = this.findOp(mnemonic)
        if index < 0 {
            if is_vex && mnemonic.length > 1 {
                /* v 前缀：先找它自己的表项（vperm2f128 这类），再回退到基础名 */
                var base_name = mnemonic.substring(1, mnemonic.length - 1)
                index = this.findOp(base_name)
                if index < 0 || this.table[index].vex == 0 {
                    return false
                }
            } else {
                return false
            }
        }
        var op = this.table[index]
        var vex_mode = is_vex && op.vex > 0
        /* store 形态：目标是内存时换成"写回内存"的那条编码 */
        if op.form == SimdForm.SformRegRm && operands.length > 0 &&
           simd_operand_is_memory(operands[0]) {
            var store_index = this.findVariant(op.name, SimdForm.SformStore)
            if store_index >= 0 {
                op = this.table[store_index]
            }
        }
        /* 立即数分组形态（psllw xmm1, 4 这类）：最后一个是立即数时改走分组号 */
        if op.form != SimdForm.SformGroupImm && op.imm == 0 && operands.length > 0 &&
           asm_is_number(operands[operands.length - 1]) {
            var group_index = this.findVariant(op.name, SimdForm.SformGroupImm)
            if group_index >= 0 {
                op = this.table[group_index]
            }
        }
        if op.form == SimdForm.SformNone {
            this.emitNoOperand(op, vex_mode, mnemonic)
            return true
        }
        this.emitStandard(op, vex_mode, operands, line_number)
        return true
    }

    /* emms / vzeroupper / vzeroall */
    emitNoOperand(op: SimdOp, vex_mode: bool, mnemonic: string) {
        if vex_mode {
            this.owner.encoder.emitByte(0xC5)
            var last = 0xF8
            if mnemonic == "vzeroall" {
                last = 0xFC
            }
            this.owner.encoder.emitByte(last)
            this.owner.encoder.emitByte(op.opcode)
            return
        }
        this.owner.encoder.emitByte(0x0F)
        this.owner.encoder.emitByte(op.opcode)
    }

    /* 操作数 → 寄存器编号：先看 SIMD 寄存器，再看通用寄存器 */
    operandRegister(text: string): int {
        var number = simd_register_number(text)
        if number >= 0 {
            return number
        }
        return asm_register_number(text)
    }

    /* rm 操作数里"参与 REX.B / VEX.B 的那个寄存器"（内存取基址） */
    rmRegisterNumber(text: string): int {
        if simd_operand_is_memory(text) {
            var memory = asm_parse_memory(text)
            if memory.valid && memory.baseReg >= 0 {
                return memory.baseReg
            }
            return 0
        }
        return this.operandRegister(asm_trim(text))
    }

    /* ------------------------------------------------------------ 常规形态 */

    emitStandard(op: SimdOp, vex_mode: bool, operands: Vector<string>, line_number: int) {
        var count = operands.length
        var imm_value = 0
        if op.imm == 1 {
            if count < 2 || !asm_is_number(operands[count - 1]) {
                this.fail("汇编：" + op.name + " 需要一个立即数作为最后一个操作数",
                          line_number)
                return
            }
            imm_value = asm_number(operands[count - 1])
            count -= 1
        }
        var reg_field = 0
        var vvvv = 0
        var rm_text = ""
        var vector_text = ""
        if op.form == SimdForm.SformRegRm {
            if count < 2 {
                this.fail("汇编：" + op.name + " 需要两个操作数", line_number)
                return
            }
            reg_field = this.operandRegister(operands[0])
            vector_text = operands[0]
            if vex_mode && op.vex == 2 {
                vvvv = this.operandRegister(operands[1])
                rm_text = operands[2]
            } else {
                rm_text = operands[1]
            }
        } else if op.form == SimdForm.SformStore {
            if count < 2 {
                this.fail("汇编：" + op.name + " 需要两个操作数", line_number)
                return
            }
            reg_field = this.operandRegister(operands[1])
            vector_text = operands[1]
            rm_text = operands[0]
            if vex_mode && op.vex == 2 && count >= 3 {
                vvvv = this.operandRegister(operands[2])
            }
        } else if op.form == SimdForm.SformGroupImm {
            if vex_mode {
                /* vpsllw xmm0, xmm1, 3：分组指令的 VEX 形式是 NDD——
                 * 目标在 vvvv，源在 rm（与 legacy 的"目标在 rm"相反） */
                if count < 2 {
                    this.fail("汇编：" + op.name + " 需要两个寄存器操作数", line_number)
                    return
                }
                vvvv = this.operandRegister(operands[0])
                vector_text = operands[0]
                rm_text = operands[1]
            } else {
                if count < 1 {
                    this.fail("汇编：" + op.name + " 缺少操作数", line_number)
                    return
                }
                rm_text = operands[0]
                vector_text = operands[0]
            }
            reg_field = op.digit
        } else if op.form == SimdForm.SformToGpr {
            if count < 2 {
                this.fail("汇编：" + op.name + " 需要两个操作数", line_number)
                return
            }
            reg_field = this.operandRegister(operands[0])
            rm_text = operands[1]
            vector_text = operands[1]
        } else if op.form == SimdForm.SformFromGpr {
            if count < 2 {
                this.fail("汇编：" + op.name + " 需要两个操作数", line_number)
                return
            }
            reg_field = this.operandRegister(operands[0])
            vector_text = operands[0]
            rm_text = operands[1]
            if vex_mode && op.vex == 2 {
                vvvv = this.operandRegister(operands[2])
            }
        } else if op.form == SimdForm.SformGprRm {
            if count < 2 {
                this.fail("汇编：" + op.name + " 需要两个操作数", line_number)
                return
            }
            reg_field = this.operandRegister(operands[0])
            rm_text = operands[1]
        }
        if reg_field < 0 || (op.form != SimdForm.SformStore && !simd_operand_is_memory(rm_text) &&
                             this.operandRegister(rm_text) < 0) {
            this.fail("汇编：" + op.name + " 的操作数无法解析", line_number)
            return
        }
        var prefix_code = op.xmmPrefix
        var l_bit = 0
        if vector_text.length > 0 {
            var register_class = simd_register_class(vector_text)
            if register_class == 1 {
                prefix_code = op.mmPrefix
            } else if register_class == 3 {
                l_bit = 1
            }
        }
        if vex_mode {
            this.emitVex(op, reg_field, vvvv, l_bit, rm_text, imm_value, line_number)
            return
        }
        this.emitLegacy(op, prefix_code, reg_field, rm_text, imm_value, line_number)
    }

    /* legacy（MMX / SSE）编码：前缀 → REX → 0F[38|3A] opcode → ModRM[+imm8] */
    emitLegacy(op: SimdOp, prefix_code: int, reg_field: int, rm_text: string,
               imm_value: int, line_number: int) {
        this.emitPrefixByte(prefix_code)
        var rm_number = this.rmRegisterNumber(rm_text)
        if op.w == 1 || reg_field >= 8 || rm_number >= 8 {
            this.owner.encoder.emitRex(op.w, reg_field, rm_number)
        }
        this.owner.encoder.emitByte(0x0F)
        if op.map == SimdMap.Simap0F38 {
            this.owner.encoder.emitByte(0x38)
        } else if op.map == SimdMap.Simap0F3A {
            this.owner.encoder.emitByte(0x3A)
        }
        this.owner.encoder.emitByte(op.opcode & 0xFF)
        this.emitModRmRm(reg_field, rm_text, line_number)
        if op.imm == 1 {
            this.owner.encoder.emitByte(imm_value & 0xFF)
        }
    }

    /* VEX 编码：两字节前缀够用时用 C5，否则 C4 三字节 */
    emitVex(op: SimdOp, reg_field: int, vvvv: int, l_bit: int, rm_text: string,
            imm_value: int, line_number: int) {
        var rm_number = this.rmRegisterNumber(rm_text)
        var reg_high = reg_field >= 8
        var rm_high = rm_number >= 8
        if op.map == SimdMap.Simap0F && op.w == 0 && !reg_high && !rm_high {
            this.owner.encoder.emitByte(0xC5)
            var byte2 = 0x80
            byte2 = byte2 | (((~vvvv) & 0xF) << 3)
            byte2 = byte2 | (l_bit << 2)
            byte2 = byte2 | op.xmmPrefix
            this.owner.encoder.emitByte(byte2)
            this.owner.encoder.emitByte(op.opcode & 0xFF)
        } else {
            this.owner.encoder.emitByte(0xC4)
            var byte2 = 0
            if !reg_high {
                byte2 = 0x80
            }
            byte2 = byte2 | 0x40
            if !rm_high {
                byte2 = byte2 | 0x20
            }
            byte2 = byte2 | (op.map + 1)
            this.owner.encoder.emitByte(byte2)
            var byte3 = 0
            if op.w == 1 {
                byte3 = 0x80
            }
            byte3 = byte3 | (((~vvvv) & 0xF) << 3)
            byte3 = byte3 | (l_bit << 2)
            byte3 = byte3 | op.xmmPrefix
            this.owner.encoder.emitByte(byte3)
            this.owner.encoder.emitByte(op.opcode & 0xFF)
        }
        this.emitModRmRm(reg_field, rm_text, line_number)
        if op.imm == 1 {
            this.owner.encoder.emitByte(imm_value & 0xFF)
        }
    }

    emitPrefixByte(prefix_code: int) {
        if prefix_code == SimdPrefixCode.Spfx66 {
            this.owner.encoder.emitByte(0x66)
        } else if prefix_code == SimdPrefixCode.SpfxF3 {
            this.owner.encoder.emitByte(0xF3)
        } else if prefix_code == SimdPrefixCode.SpfxF2 {
            this.owner.encoder.emitByte(0xF2)
        }
    }

    /* ------------------------------------------------------------ ModRM */

    /* 发 ModRM：reg_field 是 reg 字段，rm 操作数是寄存器或 [base+disp] / [rip+符号] */
    emitModRmRm(reg_field: int, rm_text: string, line_number: int) {
        var trimmed = asm_trim(rm_text)
        if trimmed.length > 0 && trimmed.charCodeAt(0) == '[' {
            var memory = asm_parse_memory(trimmed)
            if !memory.valid {
                this.fail("汇编：无法解析内存操作数 '" + rm_text + "'", line_number)
                this.owner.encoder.emitModRm(3, reg_field, 0)
                return
            }
            if memory.symbol.length > 0 {
                this.owner.encoder.emitModRm(0, reg_field, 5)
                this.owner.image.emitter.addFixup(this.owner.fixupKindOf(memory.symbol),
                                                  memory.symbol)
                return
            }
            this.emitMemoryModRm(reg_field, memory.baseReg, memory.disp)
            return
        }
        var number = this.operandRegister(trimmed)
        if number < 0 {
            this.fail("汇编：操作数必须是寄存器或内存 '" + rm_text + "'", line_number)
            number = 0
        }
        this.owner.encoder.emitModRm(3, reg_field, number)
    }

    /* [base + disp] 的 ModRM/SIB 编码（与 X64Encoder 的约定一致） */
    emitMemoryModRm(reg_field: int, base_reg: int, disp: int) {
        var low = base_reg & 7
        if low == 4 {
            /* rsp / r12 作为基址必须带 SIB */
            if disp == 0 && low != 5 {
                this.owner.encoder.emitModRm(0, reg_field, 4)
                this.owner.encoder.emitByte(0x24)
                return
            }
            if disp >= -128 && disp <= 127 {
                this.owner.encoder.emitModRm(1, reg_field, 4)
                this.owner.encoder.emitByte(0x24)
                this.owner.encoder.emitByte(disp & 0xFF)
                return
            }
            this.owner.encoder.emitModRm(2, reg_field, 4)
            this.owner.encoder.emitByte(0x24)
            this.owner.image.emitter.emitInt32(disp)
            return
        }
        if disp == 0 && low != 5 {
            this.owner.encoder.emitModRm(0, reg_field, base_reg)
            return
        }
        if disp >= -128 && disp <= 127 {
            this.owner.encoder.emitModRm(1, reg_field, base_reg)
            this.owner.encoder.emitByte(disp & 0xFF)
            return
        }
        this.owner.encoder.emitModRm(2, reg_field, base_reg)
        this.owner.image.emitter.emitInt32(disp)
    }

    /* ------------------------------------------------------------ movd / movq */

    /* movd / movq：同一助记符按操作数类别决定方向与操作码
     *   向量 ← 通用：66 (REX.W) 0F 6E /r
     *   通用 ← 向量：66 (REX.W) 0F 7E /r
     *   mm   ← mm/内存：0F 6F /r      内存 ← mm：0F 7F /r
     *   xmm  ← xmm/内存：F3 0F 7E /r  内存 ← xmm：66 0F D6 /r */
    emitMovGpr(mnemonic: string, operands: Vector<string>, line_number: int) {
        if operands.length != 2 {
            this.fail("汇编：" + mnemonic + " 需要两个操作数", line_number)
            return
        }
        var is_vex = mnemonic.charCodeAt(0) == 'v'
        var wide = 0
        if mnemonic == "movq" || mnemonic == "vmovq" {
            wide = 1
        }
        var destination = asm_trim(operands[0])
        var source = asm_trim(operands[1])
        var destination_class = simd_register_class(destination)
        var source_class = simd_register_class(source)
        var destination_gpr = asm_register_number(destination)
        var source_gpr = asm_register_number(source)
        /* 向量 ← 通用寄存器 */
        if destination_class >= 1 && destination_class <= 2 && source_gpr >= 0 {
            this.emitMovVectorGpr(is_vex, destination_class, wide, 0x6E,
                                  this.operandRegister(destination), source, line_number)
            return
        }
        /* 通用寄存器 ← 向量 */
        if source_class >= 1 && source_class <= 2 && destination_gpr >= 0 {
            this.emitMovVectorGpr(is_vex, source_class, wide, 0x7E,
                                  this.operandRegister(source), destination, line_number)
            return
        }
        if destination_class == 1 {
            this.emitMovVectorVector(0, 0x6F, destination, source, line_number)
            return
        }
        if source_class == 1 {
            this.emitMovVectorVector(0, 0x7F, source, destination, line_number)
            return
        }
        if destination_class == 2 {
            this.emitMovVectorVector(SimdPrefixCode.SpfxF3, 0x7E, destination, source, line_number)
            return
        }
        if source_class == 2 {
            this.emitMovVectorVector(SimdPrefixCode.Spfx66, 0xD6, source, destination, line_number)
            return
        }
        this.fail("汇编：" + mnemonic + " 的操作数组合不支持", line_number)
    }

    /* 向量寄存器 ↔ 通用寄存器（reg 字段是向量，rm 是通用寄存器） */
    emitMovVectorGpr(is_vex: bool, vector_class: int, wide: int, opcode: int,
                     vector_register: int, gpr_text: string, line_number: int) {
        var prefix_code = SimdPrefixCode.Spfx66
        if vector_class == 1 {
            prefix_code = SimdPrefixCode.SpfxNone
        }
        if is_vex {
            var op = new SimdOp("vmov", SimdMap.Simap0F, opcode, prefix_code, prefix_code,
                                -1, 0, SimdForm.SformRegRm, 1, wide)
            this.emitVex(op, vector_register, 0, 0, gpr_text, 0, line_number)
            return
        }
        var legacy = new SimdOp("mov", SimdMap.Simap0F, opcode, prefix_code, prefix_code,
                                -1, 0, SimdForm.SformRegRm, 0, wide)
        this.emitLegacy(legacy, prefix_code, vector_register, gpr_text, 0, line_number)
    }

    /* 向量 ↔ 向量 / 内存（reg 字段是源或目标向量，rm 是另一侧） */
    emitMovVectorVector(prefix_code: int, opcode: int, register_text: string,
                        rm_text: string, line_number: int) {
        var op = new SimdOp("mov", SimdMap.Simap0F, opcode, prefix_code, prefix_code,
                            -1, 0, SimdForm.SformRegRm, 0, 0)
        this.emitLegacy(op, prefix_code, this.operandRegister(register_text), rm_text,
                        0, line_number)
    }
}
