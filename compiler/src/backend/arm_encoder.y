// ============================================================================
// compiler / backend —— arm（ARMv7-A32）指令编码 + ELF32 目标文件写出
//
// 为什么直接发字节：
//   与 x64 后端同一个理由——不让"汇编文本 + 自研汇编器"成为必经环节，
//   指令选择的结果就是最终机器码；重定位在发码时登记，落盘时统一整理成
//   ELF32 的 .rel.text。
//
// 编码约定（A32）：
//   * 数据运算三种形式：寄存器、8 位立即数 + 偶数位移、movw/movt 全 32 位；
//     立即数不可编码时自动退化成 r12(IP) 中转，调用方无需关心；
//   * 访存统一用 [Rn, #±imm12]，超出范围时先用 r12 算出地址再访存；
//   * 函数内分支就地回填 imm24（ARM 的 PC = 当前指令 + 8）；
//   * 函数 / 外部符号的 bl 一律登记 R_ARM_CALL，由链接器最终定值；
//   * 取数据地址用 movw/movt + R_ARM_MOVW_ABS_NC / R_ARM_MOVT_ABS。
//
// 表格常量统一用 enum 而不是 const：enum 成员是编译期常量（不占运行期槽位），
// 而 const 会消耗每个函数的临时槽预算（旧编译器上限 254 个）。
//
// 重定位号取自 ARM ELF ABI（AAELF32）：
//   2 = R_ARM_ABS32，28 = R_ARM_CALL，43 = R_ARM_MOVW_ABS_NC，44 = R_ARM_MOVT_ABS。
//
// 注意：r12(IP) 是 AAPCS 规定的临时寄存器，本后端只用它做地址计算，
// 因此 loadWord / storeWord 的目标寄存器绝不能是 r12。
// ============================================================================

import "fs"

/* ---------------------------------------------------------------- 通用寄存器 */

enum ArmRegister: int {
    R0 = 0,
    R1 = 1,
    R2 = 2,
    R3 = 3,
    /* fp：帧指针（AAPCS 的 r11） */
    Fp = 11,
    /* ip：过程内临时寄存器（AAPCS 的 r12） */
    Ip = 12,
    Sp = 13,
    /* lr：返回地址（r14） */
    Lr = 14,
    /* pc：程序计数器（r15） */
    Pc = 15
}

/* ---------------------------------------------------------------- 条件码 */

enum ArmCondition: int {
    CondEq = 0,
    CondNe = 1,
    CondGe = 10,
    CondLt = 11,
    CondGt = 12,
    CondLe = 13,
    CondAl = 14
}

/* ---------------------------------------------------------------- 数据运算操作码 */

enum ArmOpcode: int {
    OpAnd = 0,
    OpEor = 1,
    OpSub = 2,
    OpRsb = 3,
    OpAdd = 4,
    OpCmp = 10,
    OpOrr = 12,
    OpMov = 13,
    OpMvn = 15
}

/* ---------------------------------------------------------------- 寄存器移位种类 */

/* 寄存器控制移位形式中 bit4=1，bit6-5 表示移位类型 */
enum ArmShift: int {
    ShiftLsl = 0x10,
    ShiftAsr = 0x50
}

/* ---------------------------------------------------------------- 重定位号 */

enum ArmReloc: int {
    RelocAbs32 = 2,
    RelocCall = 28,
    RelocMovw = 43,
    RelocMovt = 44
}

/* ---------------------------------------------------------------- 节索引 */

/* ELF32 目标文件的固定节布局（NULL 必须位于索引 0） */
enum ArmSection: int {
    SecNull = 0,
    SecText = 1,
    SecRelText = 2,
    SecRodata = 3,
    SecSymtab = 4,
    SecStrtab = 5,
    SecShstrtab = 6,
    SecCount = 7
}

/* ELF32 节类型 */
enum ArmSectionType: int {
    ShtProgbits = 1,
    ShtSymtab = 2,
    ShtStrtab = 3,
    ShtRel = 9
}

/* ELF32 节标志 */
enum ArmSectionFlag: int {
    ShfAlloc = 2,
    ShfExecinstr = 4
}

/* 符号 st_info = (绑定 << 4) | 类型 */
enum ArmSymbolInfo: int {
    SymLocalObject = 1,
    SymLocalSection = 3,
    SymGlobalNotype = 16,
    SymGlobalFunc = 18
}

/* ---------------------------------------------------------------- 重定位登记 */

/* 待处理的重定位种类 */
enum ArmFixupKind: int {
    /* 函数内分支：发码后回填 imm24，不产生 ELF 重定位 */
    AfkBranch = 0,
    /* bl 函数/外部符号 → R_ARM_CALL */
    AfkCall = 1,
    /* movw 取地址低 16 位 → R_ARM_MOVW_ABS_NC */
    AfkMovw = 2,
    /* movt 取地址高 16 位 → R_ARM_MOVT_ABS */
    AfkMovt = 3
}

/* 一条待解析引用：位置 + 种类 + 目标名字 */
class ArmFixup {
    var position: int = 0
    var kind: int = ArmFixupKind.AfkBranch
    var name: string = ""

    init(position: int, kind: int, name: string) {
        this.position = position
        this.kind = kind
        this.name = name
    }
}

/* 32 位循环右移（用于判断 8 位立即数能否编码） */
function arm_rotate_right_32(value: int, bits: int): int {
    var x = value & 0xFFFFFFFF
    if bits == 0 {
        return x
    }
    var low = x >> bits
    var high = (x << (32 - bits)) & 0xFFFFFFFF
    return (low | high) & 0xFFFFFFFF
}

/* 重定位种类 → ARM ELF 重定位号 */
function arm_relocation_type(kind: int): int {
    if kind == ArmFixupKind.AfkCall {
        return ArmReloc.RelocCall
    }
    if kind == ArmFixupKind.AfkMovw {
        return ArmReloc.RelocMovw
    }
    if kind == ArmFixupKind.AfkMovt {
        return ArmReloc.RelocMovt
    }
    return ArmReloc.RelocAbs32
}

/* 往缓冲区追加一段 ASCII（ELF 的符号名 / 节名都是字节串） */
function arm_append_ascii(buffer: Buffer, text: string): void {
    var index = 0
    while index < text.length {
        buffer.writeUint8(text.charCodeAt(index) & 255)
        index += 1
    }
}

/* 追加"以 0 结尾的名字"，返回它在缓冲区中的起始偏移 */
function arm_append_name(buffer: Buffer, text: string): int {
    var offset = buffer.length()
    arm_append_ascii(buffer, text)
    buffer.writeUint8(0)
    return offset
}

/* ---------------------------------------------------------------- 编码器 */

class ArmEncoder {
    var emitter: ByteEmitter
    var fixups: Vector<ArmFixup>

    init(emitter: ByteEmitter) {
        this.emitter = emitter
        this.fixups = []
    }

    position(): int {
        return this.emitter.position()
    }

    /* 发一条 32 位指令字（小端） */
    emitWord(value: int): void {
        this.emitter.emitInt32(value & 0xFFFFFFFF)
    }

    /* ------------------------------------------------------------ 立即数 */

    /* 8 位立即数 + 偶数位移的编码；不可编码返回 -1 */
    encodeImmediate(value: int): int {
        var raw = value & 0xFFFFFFFF
        var rotation = 0
        while rotation < 16 {
            var candidate = arm_rotate_right_32(raw, rotation * 2)
            if candidate <= 255 {
                return (rotation << 8) | candidate
            }
            rotation += 1
        }
        return -1
    }

    /* ------------------------------------------------------------ 数据运算 */

    /* 数据运算（寄存器形式）：opcode Rd = Rn op Rm */
    dataRegister(condition: int, opcode: int, set_flags: bool, rn: int,
                 rd: int, rm: int): void {
        var word = (condition << 28) | (opcode << 21) | (rn << 16) | (rd << 12) | (rm & 15)
        if set_flags {
            word = word | (1 << 20)
        }
        this.emitWord(word)
    }

    /* 数据运算（立即数形式）；立即数不可编码时返回 false，由调用方退化 */
    dataImmediate(condition: int, opcode: int, set_flags: bool, rn: int,
                  rd: int, value: int): bool {
        var encoded = this.encodeImmediate(value)
        if encoded < 0 {
            return false
        }
        var word = (condition << 28) | (1 << 25) | (opcode << 21) | (rn << 16) |
                   (rd << 12) | encoded
        if set_flags {
            word = word | (1 << 20)
        }
        this.emitWord(word)
        return true
    }

    /* mov Rd, #imm（不可编码时退化成 movw/movt） */
    movImmediate(rd: int, value: int): void {
        if this.dataImmediate(ArmCondition.CondAl, ArmOpcode.OpMov, false, 0, rd, value) {
            return
        }
        this.movUnsigned(rd, value)
    }

    /* movw + movt：任意 32 位常数（负值同样按补码拆分） */
    movUnsigned(rd: int, value: int): void {
        var low = value & 0xFFFF
        var high = (value >> 16) & 0xFFFF
        this.movwImmediate(rd, low)
        if high != 0 {
            this.movtImmediate(rd, high)
        }
    }

    /* movw Rd, #imm16：写低半字，同时清零高半字 */
    movwImmediate(rd: int, value: int): void {
        var imm = value & 0xFFFF
        this.emitWord(0xE3000000 | ((imm & 0xF000) << 4) | ((rd & 15) << 12) | (imm & 0x0FFF))
    }

    /* movt Rd, #imm16：只改写高半字 */
    movtImmediate(rd: int, value: int): void {
        var imm = value & 0xFFFF
        this.emitWord(0xE3400000 | ((imm & 0xF000) << 4) | ((rd & 15) << 12) | (imm & 0x0FFF))
    }

    /* mov Rd, Rm */
    movRegister(rd: int, rm: int): void {
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpMov, false, 0, rd, rm)
    }

    /* add Rd, Rn, #imm */
    addImmediate(rd: int, rn: int, value: int): void {
        if this.dataImmediate(ArmCondition.CondAl, ArmOpcode.OpAdd, false, rn, rd, value) {
            return
        }
        this.movUnsigned(ArmRegister.Ip, value)
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpAdd, false, rn, rd,
                          ArmRegister.Ip)
    }

    /* sub Rd, Rn, #imm */
    subtractImmediate(rd: int, rn: int, value: int): void {
        if this.dataImmediate(ArmCondition.CondAl, ArmOpcode.OpSub, false, rn, rd, value) {
            return
        }
        this.movUnsigned(ArmRegister.Ip, value)
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpSub, false, rn, rd,
                          ArmRegister.Ip)
    }

    /* rsb Rd, Rn, #0（取负） */
    negateRegister(rd: int, rn: int): void {
        this.dataImmediate(ArmCondition.CondAl, ArmOpcode.OpRsb, false, rn, rd, 0)
    }

    /* mvn Rd, Rm（按位取反） */
    complementRegister(rd: int, rm: int): void {
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpMvn, false, 0, rd, rm)
    }

    /* 加法 / 减法 / 逻辑运算（寄存器形式） */
    addRegisters(rd: int, rn: int, rm: int): void {
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpAdd, false, rn, rd, rm)
    }

    subtractRegisters(rd: int, rn: int, rm: int): void {
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpSub, false, rn, rd, rm)
    }

    andRegisters(rd: int, rn: int, rm: int): void {
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpAnd, false, rn, rd, rm)
    }

    orRegisters(rd: int, rn: int, rm: int): void {
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpOrr, false, rn, rd, rm)
    }

    exclusiveOrRegisters(rd: int, rn: int, rm: int): void {
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpEor, false, rn, rd, rm)
    }

    /* mul Rd, Rn, Rm（低 32 位） */
    multiply(rd: int, rn: int, rm: int): void {
        this.emitWord(0xE0000090 | ((rd & 15) << 16) | ((rm & 15) << 8) | (rn & 15))
    }

    /* sdiv Rd, Rn, Rm（ARMv7 的整数除法扩展） */
    divideSigned(rd: int, rn: int, rm: int): void {
        this.emitWord(0xE710F010 | ((rd & 15) << 16) | ((rm & 15) << 8) | (rn & 15))
    }

    /* 寄存器控制移位：Rd = Rm <shift> Rs */
    shiftRegister(rd: int, rm: int, shift_register: int, shift_kind: int): void {
        this.emitWord(0xE1A00000 | ((rd & 15) << 12) | ((shift_register & 15) << 8) |
                      shift_kind | (rm & 15))
    }

    /* ------------------------------------------------------------ 比较 */

    /* cmp Rn, Rm（只置标志） */
    compareRegisters(rn: int, rm: int): void {
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpCmp, true, rn, 0, rm)
    }

    /* cmp Rn, #imm（不可编码时用 r12 中转） */
    compareImmediate(rn: int, value: int): void {
        if this.dataImmediate(ArmCondition.CondAl, ArmOpcode.OpCmp, true, rn, 0, value) {
            return
        }
        this.movUnsigned(ArmRegister.Ip, value)
        this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpCmp, true, rn, 0,
                          ArmRegister.Ip)
    }

    /* ------------------------------------------------------------ 访存 */

    /* ldr Rd, [Rn, #offset]：offset 可为负，超范围时先用 r12 算地址 */
    loadWord(rd: int, rn: int, offset: int): void {
        if offset >= 0 && offset <= 4095 {
            this.emitWord(0xE5900000 | ((rn & 15) << 16) | ((rd & 15) << 12) | offset)
            return
        }
        if offset < 0 && offset >= -4095 {
            this.emitWord(0xE5100000 | ((rn & 15) << 16) | ((rd & 15) << 12) | (0 - offset))
            return
        }
        this.addressInIp(rn, offset)
        this.emitWord(0xE59C0000 | ((rd & 15) << 12))
    }

    /* str Rd, [Rn, #offset] */
    storeWord(rd: int, rn: int, offset: int): void {
        if offset >= 0 && offset <= 4095 {
            this.emitWord(0xE5800000 | ((rn & 15) << 16) | ((rd & 15) << 12) | offset)
            return
        }
        if offset < 0 && offset >= -4095 {
            this.emitWord(0xE5000000 | ((rn & 15) << 16) | ((rd & 15) << 12) | (0 - offset))
            return
        }
        this.addressInIp(rn, offset)
        this.emitWord(0xE58C0000 | ((rd & 15) << 12))
    }

    /* r12 = Rn ± offset（offset 超出 ±4095 时使用） */
    addressInIp(rn: int, offset: int): void {
        var magnitude = offset
        if magnitude < 0 {
            magnitude = 0 - magnitude
        }
        this.movUnsigned(ArmRegister.Ip, magnitude)
        if offset < 0 {
            this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpSub, false, rn,
                              ArmRegister.Ip, ArmRegister.Ip)
        } else {
            this.dataRegister(ArmCondition.CondAl, ArmOpcode.OpAdd, false, rn,
                              ArmRegister.Ip, ArmRegister.Ip)
        }
    }

    /* push {寄存器集合} */
    pushRegisters(mask: int): void {
        this.emitWord(0xE92D0000 | (mask & 0xFFFF))
    }

    /* pop {寄存器集合} */
    popRegisters(mask: int): void {
        this.emitWord(0xE8BD0000 | (mask & 0xFFFF))
    }

    /* ------------------------------------------------------------ 分支与调用 */

    /* b/b<cond> label：先发 0，函数发完后由代码生成器回填 imm24 */
    branch(condition: int, label: string): void {
        this.fixups.add(new ArmFixup(this.position(), ArmFixupKind.AfkBranch, label))
        this.emitWord((condition << 28) | 0x0A000000)
    }

    /* bl symbol：登记 R_ARM_CALL。
     * imm24 预置 -2，等价于把"PC = 本指令 + 8"的流水线偏移写进加数，
     * 这样链接器按 (S + A - P) / 4 回填即可落到目标符号（与 GCC 约定一致）。 */
    branchLink(symbol: string): void {
        this.fixups.add(new ArmFixup(this.position(), ArmFixupKind.AfkCall, symbol))
        this.emitWord(0xEB000000 | 0x00FFFFFE)
    }

    /* 回填函数内分支：delta = 目标偏移 - (本指令偏移 + 8) */
    patchBranch(position: int, delta: int): void {
        var immediate = (delta / 4) & 0xFFFFFF
        var word = this.emitter.buffer.getUint32(position)
        this.emitter.buffer.setUint32(position, (word & 0xFF000000) | immediate)
    }

    /* movw Rd, #:lower16:symbol → R_ARM_MOVW_ABS_NC */
    movwSymbol(rd: int, symbol: string): void {
        this.fixups.add(new ArmFixup(this.position(), ArmFixupKind.AfkMovw, symbol))
        this.emitWord(0xE3000000 | ((rd & 15) << 12))
    }

    /* movt Rd, #:upper16:symbol → R_ARM_MOVT_ABS */
    movtSymbol(rd: int, symbol: string): void {
        this.fixups.add(new ArmFixup(this.position(), ArmFixupKind.AfkMovt, symbol))
        this.emitWord(0xE3400000 | ((rd & 15) << 12))
    }

    /* 回填 movw / movt 的 16 位立即数（可执行文件写出时把数据标签解析成
     * 绝对地址）。imm16 的高 4 位占指令的 bit19-16，低 12 位占 bit11-0，
     * 其余位（条件码与 Rd）原样保留。 */
    patchMovHalf(position: int, half: int): void {
        var word = this.emitter.buffer.getUint32(position)
        var imm16 = half & 0xFFFF
        var patched = (word & 0xFFF0F000) | ((imm16 & 0xF000) << 4) | (imm16 & 0x0FFF)
        this.emitter.buffer.setUint32(position, patched)
    }
}

/* ---------------------------------------------------------------- 符号表条目 */

/* ELF32_Sym 的字段（st_size 恒为 0：第一版不跟踪函数长度） */
class ArmSymbol {
    var name: string = ""
    var value: int = 0
    var sectionIndex: int = 0
    var info: int = 0

    init(name: string, value: int, section_index: int, info: int) {
        this.name = name
        this.value = value
        this.sectionIndex = section_index
        this.info = info
    }
}

/* 写一条 40 字节的 ELF32 节头 */
function arm_write_section_header(out: Buffer, name_offset: int, section_type: int,
                                 flags: int, offset: int, size: int, link: int,
                                 info: int, alignment: int, entry_size: int): void {
    out.writeUint32LE(name_offset)
    out.writeUint32LE(section_type)
    out.writeUint32LE(flags)
    /* sh_addr：可重定位文件不带地址 */
    out.writeUint32LE(0)
    out.writeUint32LE(offset)
    out.writeUint32LE(size)
    out.writeUint32LE(link)
    out.writeUint32LE(info)
    out.writeUint32LE(alignment)
    out.writeUint32LE(entry_size)
}

/* ---------------------------------------------------------------- ELF32 写出 */

class ArmElfWriter {
    var code: ArmCodeGenerator
    /* 符号表（按 ELF 顺序：空符号 → 节符号 → 其它局部 → 全局 → 未定义） */
    var symbols: Vector<ArmSymbol>
    var symbolIndex: Map<string, int>
    /* 符号名在 .strtab 内的偏移 */
    var nameOffsets: Vector<int>
    /* 重定位（r_offset / r_info） */
    var relocationOffsets: Vector<int>
    var relocationInfos: Vector<int>
    var stringTable: Buffer
    var sectionNames: Buffer
    /* 各节名在 .shstrtab 内的偏移 */
    var textNameOffset: int = 0
    var relTextNameOffset: int = 0
    var rodataNameOffset: int = 0
    var symtabNameOffset: int = 0
    var strtabNameOffset: int = 0
    var shstrtabNameOffset: int = 0
    /* 布局结果（文件内偏移） */
    var textOffset: int = 0
    var relocationOffset: int = 0
    var rodataOffset: int = 0
    var symtabOffset: int = 0
    var strtabOffset: int = 0
    var shstrtabOffset: int = 0
    var sectionHeaderOffset: int = 0
    /* 第一个全局符号的下标（.symtab 的 sh_info） */
    var firstGlobal: int = 0

    init(code: ArmCodeGenerator) {
        this.code = code
        this.symbols = []
        this.symbolIndex = new Map<string, int>()
        this.nameOffsets = []
        this.relocationOffsets = []
        this.relocationInfos = []
        this.stringTable = new Buffer()
        this.sectionNames = new Buffer()
    }

    /* 把代码生成结果整理成 ELF32 可重定位目标文件（ET_REL / EM_ARM）。 */
    writeObject(path: string): bool {
        this.prepareSymbols()
        this.prepareRelocations()
        this.prepareNames()
        this.computeLayout()
        var out = new Buffer()
        this.writeElfHeader(out)
        this.writeSectionData(out)
        this.writeSymbolTable(out)
        this.writeSectionHeaders(out)
        fs.write_bytes(path, out)
        return true
    }

    /* ------------------------------------------------------------ 符号表 */

    /* 局部符号：空符号、两个节符号、.rodata 里的字符串标签 */
    prepareSymbols(): void {
        /* 0 号必须是空符号（ELF 规定） */
        this.symbols.add(new ArmSymbol("", 0, ArmSection.SecNull, 0))
        /* 节符号：链接器做"节相对"重定位时要查 */
        this.symbols.add(new ArmSymbol("", 0, ArmSection.SecText, ArmSymbolInfo.SymLocalSection))
        this.symbols.add(new ArmSymbol("", 0, ArmSection.SecRodata,
                                       ArmSymbolInfo.SymLocalSection))
        for label_name in this.code.rodata.labels.keys() {
            this.symbolIndex.set(label_name, this.symbols.length)
            this.symbols.add(new ArmSymbol(label_name, this.code.rodata.labelOffset(label_name),
                                           ArmSection.SecRodata,
                                           ArmSymbolInfo.SymLocalObject))
        }
        /* 局部符号结束的位置就是 sh_info（第一个全局符号的下标） */
        this.firstGlobal = this.symbols.length
        this.addFunctionSymbols()
        this.addUndefinedSymbols()
    }

    /* 本对象定义的函数（.text 内的全局函数符号） */
    addFunctionSymbols(): void {
        for function_name in this.code.functionOffsets.keys() {
            this.symbolIndex.set(function_name, this.symbols.length)
            this.symbols.add(new ArmSymbol(function_name,
                                           this.code.functionOffsets[function_name],
                                           ArmSection.SecText,
                                           ArmSymbolInfo.SymGlobalFunc))
        }
    }

    /* 被引用但未在本对象定义的名字 → ELF 未定义符号（由链接器解析） */
    addUndefinedSymbols(): void {
        for fixup in this.code.encoder.fixups {
            if fixup.kind == ArmFixupKind.AfkBranch {
                continue
            }
            if this.symbolIndex.has(fixup.name) {
                continue
            }
            this.symbolIndex.set(fixup.name, this.symbols.length)
            this.symbols.add(new ArmSymbol(fixup.name, 0, ArmSection.SecNull,
                                           ArmSymbolInfo.SymGlobalNotype))
        }
    }

    /* ------------------------------------------------------------ 重定位 */

    /* 函数内分支已在 resolveLocalLabels 阶段就地回填，故不进 .rel.text */
    prepareRelocations(): void {
        for fixup in this.code.encoder.fixups {
            if fixup.kind == ArmFixupKind.AfkBranch {
                continue
            }
            var symbol_position = this.symbolIndex[fixup.name]
            this.relocationOffsets.add(fixup.position)
            this.relocationInfos.add((symbol_position << 8) | arm_relocation_type(fixup.kind))
        }
    }

    /* ------------------------------------------------------------ 名字表 */

    prepareNames(): void {
        /* 偏移 0 固定为空名 */
        this.stringTable.writeUint8(0)
        var index = 0
        while index < this.symbols.length {
            var symbol_name = this.symbols[index].name
            if symbol_name.length == 0 {
                this.nameOffsets.add(0)
            } else {
                this.nameOffsets.add(arm_append_name(this.stringTable, symbol_name))
            }
            index += 1
        }
        /* 节名字符串表（第一个字节为 0，表示"无名"） */
        this.sectionNames.writeUint8(0)
        this.textNameOffset = arm_append_name(this.sectionNames, ".text")
        this.relTextNameOffset = arm_append_name(this.sectionNames, ".rel.text")
        this.rodataNameOffset = arm_append_name(this.sectionNames, ".rodata")
        this.symtabNameOffset = arm_append_name(this.sectionNames, ".symtab")
        this.strtabNameOffset = arm_append_name(this.sectionNames, ".strtab")
        this.shstrtabNameOffset = arm_append_name(this.sectionNames, ".shstrtab")
    }

    /* ------------------------------------------------------------ 布局 */

    computeLayout(): void {
        this.textOffset = align_up(52, 4)
        this.relocationOffset = align_up(this.textOffset + this.code.text.length(), 4)
        this.rodataOffset = align_up(this.relocationOffset + this.relocationOffsets.length * 8, 4)
        this.symtabOffset = align_up(this.rodataOffset + this.code.rodata.length(), 4)
        this.strtabOffset = this.symtabOffset + this.symbols.length * 16
        this.shstrtabOffset = this.strtabOffset + this.stringTable.length()
        this.sectionHeaderOffset = align_up(this.shstrtabOffset + this.sectionNames.length(), 4)
    }

    /* ELF32 文件头（52 字节） */
    writeElfHeader(out: Buffer): void {
        /* e_ident */
        out.writeUint8(0x7F)
        out.writeUint8(0x45)          /* 'E' */
        out.writeUint8(0x4C)          /* 'L' */
        out.writeUint8(0x46)          /* 'F' */
        out.writeUint8(1)             /* ELFCLASS32 */
        out.writeUint8(1)             /* ELFDATA2LSB */
        out.writeUint8(1)             /* EV_CURRENT */
        out.writeUint8(0)             /* ELFOSABI_SYSV */
        var pad_index = 0
        while pad_index < 8 {
            out.writeUint8(0)
            pad_index += 1
        }
        out.writeUint16LE(1)          /* ET_REL */
        out.writeUint16LE(40)         /* EM_ARM */
        out.writeUint32LE(1)          /* e_version */
        out.writeUint32LE(0)          /* e_entry（可重定位文件没有入口） */
        out.writeUint32LE(0)          /* e_phoff */
        out.writeUint32LE(this.sectionHeaderOffset)
        out.writeUint32LE(0x05000000) /* e_flags：EF_ARM_EABI_VER5 */
        out.writeUint16LE(52)         /* e_ehsize */
        out.writeUint16LE(0)          /* e_phentsize */
        out.writeUint16LE(0)          /* e_phnum */
        out.writeUint16LE(40)         /* e_shentsize */
        out.writeUint16LE(ArmSection.SecCount)
        out.writeUint16LE(ArmSection.SecShstrtab)
    }

    /* .text / .rel.text / .rodata 三段数据 */
    writeSectionData(out: Buffer): void {
        while out.length() < this.textOffset {
            out.writeUint8(0)
        }
        out.writeBytes(this.code.text.bytes())
        while out.length() < this.relocationOffset {
            out.writeUint8(0)
        }
        var index = 0
        while index < this.relocationOffsets.length {
            out.writeUint32LE(this.relocationOffsets[index])
            out.writeUint32LE(this.relocationInfos[index])
            index += 1
        }
        while out.length() < this.rodataOffset {
            out.writeUint8(0)
        }
        out.writeBytes(this.code.rodata.bytes())
    }

    /* .symtab / .strtab / .shstrtab */
    writeSymbolTable(out: Buffer): void {
        while out.length() < this.symtabOffset {
            out.writeUint8(0)
        }
        var index = 0
        while index < this.symbols.length {
            out.writeUint32LE(this.nameOffsets[index])
            out.writeUint32LE(this.symbols[index].value & 0xFFFFFFFF)
            out.writeUint32LE(0)                          /* st_size */
            out.writeUint8(this.symbols[index].info)
            out.writeUint8(0)                             /* st_other */
            out.writeUint16LE(this.symbols[index].sectionIndex)
            index += 1
        }
        out.writeBytes(this.stringTable.bytes())
        out.writeBytes(this.sectionNames.bytes())
    }

    /* 节头表（顺序必须与 ArmSection 的成员顺序一致） */
    writeSectionHeaders(out: Buffer): void {
        while out.length() < this.sectionHeaderOffset {
            out.writeUint8(0)
        }
        arm_write_section_header(out, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        arm_write_section_header(out, this.textNameOffset, ArmSectionType.ShtProgbits,
                                 ArmSectionFlag.ShfAlloc | ArmSectionFlag.ShfExecinstr,
                                 this.textOffset, this.code.text.length(), 0, 0, 4, 0)
        arm_write_section_header(out, this.relTextNameOffset, ArmSectionType.ShtRel, 0,
                                 this.relocationOffset, this.relocationOffsets.length * 8,
                                 ArmSection.SecSymtab, ArmSection.SecText, 4, 8)
        arm_write_section_header(out, this.rodataNameOffset, ArmSectionType.ShtProgbits,
                                 ArmSectionFlag.ShfAlloc, this.rodataOffset,
                                 this.code.rodata.length(), 0, 0, 4, 0)
        arm_write_section_header(out, this.symtabNameOffset, ArmSectionType.ShtSymtab, 0,
                                 this.symtabOffset, this.symbols.length * 16,
                                 ArmSection.SecStrtab, this.firstGlobal, 4, 16)
        arm_write_section_header(out, this.strtabNameOffset, ArmSectionType.ShtStrtab, 0,
                                 this.strtabOffset, this.stringTable.length(), 0, 0, 1, 0)
        arm_write_section_header(out, this.shstrtabNameOffset, ArmSectionType.ShtStrtab, 0,
                                 this.shstrtabOffset, this.sectionNames.length(), 0, 0, 1, 0)
    }
}
