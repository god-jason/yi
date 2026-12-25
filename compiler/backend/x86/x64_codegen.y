// ============================================================================
// compiler / backend —— MIR → x86-64 机器码
//
// 第一版策略（正确优先，性能后续提升）：
//   * 每个虚拟寄存器分配一个栈槽（-8*(vreg+1)(%rbp)）；
//   * 运算统一走 %rax/%rcx 中转，指令直接编码，不生成汇编文本；
//   * 调用遵循 Win64：前 4 个整数实参放 rcx/rdx/r8/r9，帧里保留 32 字节影子空间；
//   * 字符串常量写入 .rdata（C 字符串形式，末尾补 0），用 lea rip 取地址。
//
// 该模型与旧实现一致，但中间表示已经是结构化的 MIR，后续把"栈槽"换成
// 线性扫描寄存器分配时，只需要替换 slotFor/loadTo/storeFrom 三个入口。
// ============================================================================

import "backend" { ByteEmitter, CodeFixup, MirCodeGenerator, RegisterAllocator }
import "common" { fnv1a_text }
import "linker" { CoffWriter, Elf64ObjectWriter, PeWriter }
import "mir" { MirCompareOp, MirFunction, MirInstr, MirOpcode }
import "semantic" { SemanticContext, align_up }

import "strconv"

export class X64CodeGenerator implements MirCodeGenerator {
    var context: SemanticContext
    var emitter: ByteEmitter
    var dataEmitter: ByteEmitter
    var encoder: X64Encoder
    /* 函数符号 → .text 内偏移 */
    var functionOffsets: Map<string, int>
    /* 数据标签 → .rdata 内偏移（由 dataEmitter 的标签表提供） */
    var stringCache: Map<string, string>
    var errors: int
    var dataCounter: int
    /* 寄存器分配结果：vreg → 物理寄存器（被调者保存），未出现则走栈槽 */
    var allocation: Map<int, int> = new Map<int, int>()
    var allocator: RegisterAllocator
    var currentFrame: int = 0
    /* 调试开关：关掉后全部走栈槽（用于隔离寄存器分配相关的问题） */
    var enableRegisters: bool = true
    /* 入口桩在 .text 中的偏移（供目标文件/可执行文件写出使用） */
    var entryStubOffset: int = 0
    /* 数据标签前缀（每个函数一个，合并时避免标签冲突） */
    var labelPrefix: string = ""
    /* 全局变量 → 初值（.data 节由目标文件写出器分配） */
    var globalInitials: Map<string, int> = new Map<string, int>()
    /* 后端内部生成的标签计数器（每个函数重置） */
    var generatedLabelCount: int = 0
    /* 当前函数名：后端内部标签（gen*）必须全函数唯一。串行模式下多个函数
     * 共用一个发射器，标签名相同会让后一个函数的同名标签覆盖前一个。 */
    var functionLabelPrefix: string = ""
    /* 字符串字面量缓存槽的序号（整个程序唯一） */
    var stringLiteralSerial: int = 0
    /* 聚合值 vreg → 帧内缓冲偏移（rbp 相对，最低地址）；wideBytes 是本帧总量 */
    var wideOffsets: Map<int, int> = new Map<int, int>()
    var wideBytes: int = 0

    /* 生成函数内唯一的后端标签（与 MIR 标签共用前缀，避免合并冲突） */
    allocLabel(): string {
        var label = this.labelPrefix + this.functionLabelPrefix +
                    "gen" + (string)this.generatedLabelCount
        this.generatedLabelCount += 1
        return label
    }

    init(context: SemanticContext, enable_registers: bool) {
        this.context = context
        this.emitter = new ByteEmitter()
        this.dataEmitter = new ByteEmitter()
        this.encoder = new X64Encoder(this.emitter)
        this.functionOffsets = new Map<string, int>()
        this.stringCache = new Map<string, string>()
        this.errors = 0
        this.dataCounter = 0
        this.allocation = new Map<int, int>()
        this.allocator = new RegisterAllocator()
        this.currentFrame = 0
        this.enableRegisters = enable_registers
        this.entryStubOffset = 0
        this.labelPrefix = ""
        this.globalInitials = new Map<string, int>()
        this.stringLiteralSerial = 0
        this.wideOffsets = new Map<int, int>()
        this.wideBytes = 0
    }

    /* 登记全局变量（初值只支持整数字面量，其余按 0） */
    declareGlobal(symbol_name: string, initial: int) {
        if !this.globalInitials.has(symbol_name) {
            this.globalInitials.set(symbol_name, initial)
        }
    }

    /* 合并另一个（可能由别的线程生成的）函数单元：
     * 代码按顺序追加，fixup/函数偏移/数据标签整体平移。 */
    mergeFrom(other: X64CodeGenerator) {
        var text_base = this.emitter.position()
        var other_code = other.emitter.bytes()
        var byte_index = 0
        while byte_index < other_code.length {
            this.emitter.emitByte(other_code[byte_index])
            byte_index += 1
        }
        for fixup in other.emitter.fixups {
            this.emitter.fixups.push(new CodeFixup(fixup.position + text_base,
                                                  fixup.kind, fixup.name))
        }
        for symbol_name in other.functionOffsets.keys() {
            this.functionOffsets.set(symbol_name,
                                     other.functionOffsets[symbol_name] + text_base)
        }
        /* 函数内标签也要随代码整体平移：并行模式下每个函数由独立单元生成，
         * 标签表在合并时才汇入主发射器，最终统一回填 rel32。 */
        for label_name in other.emitter.labels.keys() {
            this.emitter.labels.set(label_name, other.emitter.labels[label_name] + text_base)
        }
        var data_base = this.dataEmitter.position()
        var other_data = other.dataEmitter.bytes()
        var data_index = 0
        while data_index < other_data.length {
            this.dataEmitter.emitByte(other_data[data_index])
            data_index += 1
        }
        for label_name in other.dataEmitter.labels.keys() {
            this.dataEmitter.labels.set(label_name,
                                        other.dataEmitter.labels[label_name] + data_base)
        }
    }

    errorCount(): int {
        return this.errors
    }

    /* 写出目标文件（.y → .o）：按目标平台选择 COFF（Windows）或 ELF（Linux）。 */
    writeObject(path: string): bool {
        var writer = new CoffWriter(this, this.entryStubOffset)
        return writer.writeObject(path)
    }

    /* 按平台写出目标文件：ELF 目标文件才能交给 ld/gcc 链接。 */
    writeObjectForPlatform(path: string, platform_name: string): bool {
        if platform_name == "linux" {
            var elf_writer = new Elf64ObjectWriter(this)
            return elf_writer.write(path)
        }
        return this.writeObject(path)
    }

    /* 写出 PE32+ 可执行文件 */
    writeExecutable(path: string): bool {
        var writer = new PeWriter(this, this.entryStubOffset)
        return writer.writeExecutable(path)
    }

    backendError(message: string) {
        this.errors += 1
        this.context.bag.error(this.context.currentSource, 0, 0, "B0002", message)
    }

    /* vreg → 栈槽偏移。序言保存了 7 个被调者寄存器（rbp-8 .. rbp-56），
     * 溢出槽从 rbp-64 开始，避免与保存区重叠。 */
    slotFor(register: int): int {
        return stack_slot_offset(register)
    }

    /* 聚合值 vreg（定长数组 / POD 结构体）：值本身是帧内缓冲的地址 */
    isWideRegister(register: int): bool {
        return this.wideOffsets.has(register)
    }

    assignedRegister(register: int): int {
        if this.wideOffsets.has(register) {
            return -1
        }
        if this.allocation.has(register) {
            return this.allocation[register]
        }
        return -1
    }

    /* 把 vreg 读到目标寄存器：已分配寄存器就直接 mov，否则从栈槽取。 */
    loadTo(register: int, target_register: int) {
        /* 聚合值：算出缓冲地址（lea），后续按下标/字段偏移在这个地址上读写 */
        if this.wideOffsets.has(register) {
            this.encoder.leaStack(target_register, this.wideOffsets[register])
            return
        }
        var assigned = this.assignedRegister(register)
        if assigned >= 0 {
            if assigned != target_register {
                this.encoder.movRegReg(target_register, assigned)
            }
            return
        }
        this.encoder.loadRegFromStack(target_register, this.slotFor(register))
    }

    /* 把源寄存器写回 vreg：已分配寄存器就 mov，否则写栈槽。 */
    storeFrom(register: int, source_register: int) {
        /* 聚合值的"值"是编译期确定的缓冲地址，无法整体写入，直接忽略 */
        if this.wideOffsets.has(register) {
            return
        }
        var assigned = this.assignedRegister(register)
        if assigned >= 0 {
            if assigned != source_register {
                this.encoder.movRegReg(assigned, source_register)
            }
            return
        }
        this.encoder.storeRegToStack(this.slotFor(register), source_register)
    }

    /* ---------------------------------------------------------------- 函数 */

    generateFunction(mir: MirFunction) {
        if mir.isExtern {
            return
        }
        if this.functionOffsets.has(mir.symbolName) {
            return
        }
        this.generatedLabelCount = 0
        this.functionLabelPrefix = mir.symbolName + "$"
        this.functionOffsets.set(mir.symbolName, this.emitter.position())
        /* 线性扫描分配：把活跃区间映射到被调者保存寄存器 */
        this.allocation = new Map<int, int>()
        if this.enableRegisters {
            this.allocation = this.allocator.allocate(mir)
        }
        var local_bytes = mir.registerCount * 8
        /* 聚合值（定长数组 / POD 结构体）的内联缓冲排在局部槽之后：
         * 每个聚合 vreg 在帧内占 wideSizes[i] 字节，vreg 的值就是这块缓冲的地址。 */
        this.wideOffsets = new Map<int, int>()
        var wide_total = 0
        var wide_index = 0
        while wide_index < mir.wideRegisters.length {
            var wide_size = align_up(mir.wideSizes[wide_index], 8)
            if wide_size < 8 {
                wide_size = 8
            }
            wide_total += wide_size
            this.wideOffsets.set(mir.wideRegisters[wide_index],
                                 -(56 + local_bytes + wide_total))
            wide_index += 1
        }
        this.wideBytes = wide_total
        /* 56 字节保存区 + 局部槽 + 内联缓冲 + 32 字节影子空间，
         * frame ≡ 8 (mod 16) 保证 call 对齐 */
        var frame = align_up(56 + local_bytes + wide_total + 32, 16) + 8
        this.currentFrame = frame
        this.encoder.prologue(frame)
        /* 形参从 Win64 实参寄存器落进各自的栈槽；第 5 个起在栈上。
         * 注意偏移：入口时 [rsp] 是返回地址，[rsp+8..39] 是调用者预留的
         * 影子空间，第 5 个实参在 [rsp+40]；push rbp 之后 rbp = 入口 rsp-8，
         * 因此第 5 个实参是 [rbp+48]。 */
        var parameter_index = 0
        while parameter_index < mir.parameters.length {
            if parameter_index < 4 {
                var parameter_register = call_argument_register(parameter_index)
                this.storeFrom(mir.parameters[parameter_index], parameter_register)
            } else {
                this.encoder.loadRegFromStack(REG_RAX, 48 + (parameter_index - 4) * 8)
                this.storeFrom(mir.parameters[parameter_index], REG_RAX)
            }
            parameter_index += 1
        }
        for instr in mir.instructions {
            this.emitInstruction(mir, instr)
        }
        /* 兜底返回（正常情况下不可达） */
        this.encoder.movRegImm(REG_RAX, 0)
        this.encoder.epilogue(this.currentFrame)
    }

    labelName(mir: MirFunction, label: string): string {
        return mir.symbolName + "$" + label
    }

    /* ---------------------------------------------------------------- 指令 */

    emitInstruction(mir: MirFunction, instr: MirInstr) {
        var opcode = instr.opcode
        if opcode == MirOpcode.MoNop {
            return
        }
        if opcode == MirOpcode.MoLabel {
            this.emitter.bindLabel(this.labelName(mir, instr.target))
            return
        }
        if opcode == MirOpcode.MoJump {
            this.encoder.jmp(this.labelName(mir, instr.target))
            return
        }
        if opcode == MirOpcode.MoJumpIfZero {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.testRegReg(REG_RAX)
            this.encoder.jcc(CC_E, this.labelName(mir, instr.target))
            return
        }
        if opcode == MirOpcode.MoJumpIfNotZero {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.testRegReg(REG_RAX)
            this.encoder.jcc(CC_NE, this.labelName(mir, instr.target))
            return
        }
        if opcode == MirOpcode.MoConstInt {
            this.encoder.movRegImm(REG_RAX, instr.intValue)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoConstFloat {
            var bits = strconv.f64_bits(instr.floatValue)
            this.encoder.movRegImm(REG_RAX, bits)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoConstString {
            this.emitStringObject(instr)
            return
        }
        if opcode == MirOpcode.MoStringConcat {
            this.emitStringConcat(instr)
            return
        }
        /* 字符串比较：strcmp 后按比较码置位（内容比较，不是指针比较） */
        if opcode == MirOpcode.MoCompare && instr.typeName == "string" {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
            this.loadTo(instr.src2, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
            this.encoder.callImport("strcmp")
            this.encoder.movRegImm(REG_RCX, 0)
            this.encoder.cmpRegReg(REG_RAX, REG_RCX)
            this.encoder.setcc(compare_condition_code(instr.intValue), REG_RAX)
            this.encoder.movzxReg8(REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoVectorLiteral {
            this.emitVectorLiteral(instr)
            return
        }
        if opcode == MirOpcode.MoVectorGet {
            this.emitVectorGet(instr)
            return
        }
        if opcode == MirOpcode.MoVectorSet {
            this.emitVectorSet(instr)
            return
        }
        if opcode == MirOpcode.MoVectorAdd {
            this.emitVectorAdd(instr)
            return
        }
        if opcode == MirOpcode.MoNewMap {
            this.emitNewMap(instr)
            return
        }
        if opcode == MirOpcode.MoMapSet {
            this.emitMapSet(instr)
            return
        }
        if opcode == MirOpcode.MoMapGet {
            this.emitMapLookup(instr, false)
            return
        }
        if opcode == MirOpcode.MoMapHas {
            this.emitMapLookup(instr, true)
            return
        }
        if opcode == MirOpcode.MoLoadIndirectByte {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.loadByteFromRegDisp(REG_RAX, REG_RAX, 0)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        /* String 方法：全部内联展开（见文件末尾的 String 段落） */
        if opcode == MirOpcode.MoStringCharCodeAt {
            this.emitStringCharCodeAt(instr)
            return
        }
        if opcode == MirOpcode.MoStringSubstring {
            this.emitStringSubstring(instr)
            return
        }
        if opcode == MirOpcode.MoStringIndexOf {
            this.emitStringIndexOf(instr)
            return
        }
        if opcode == MirOpcode.MoStringEquals {
            this.emitStringEquals(instr)
            return
        }
        if opcode == MirOpcode.MoStringStartsWith {
            this.emitStringStartsWith(instr)
            return
        }
        if opcode == MirOpcode.MoStringEndsWith {
            this.emitStringEndsWith(instr)
            return
        }
        if opcode == MirOpcode.MoStringTrim {
            this.emitStringTrim(instr)
            return
        }
        if opcode == MirOpcode.MoStringToUpper {
            this.emitStringChangeCase(instr, true)
            return
        }
        if opcode == MirOpcode.MoStringToLower {
            this.emitStringChangeCase(instr, false)
            return
        }
        if opcode == MirOpcode.MoStringSplit {
            this.emitStringSplit(instr)
            return
        }
        /* 浮点算术：操作数在栈槽（builder 已把浮点 vreg 强制溢出） */
        if (opcode == MirOpcode.MoAdd || opcode == MirOpcode.MoSub ||
           opcode == MirOpcode.MoMul || opcode == MirOpcode.MoDiv) &&
           instr.typeName == "float64" {
            this.encoder.loadXmmFromStack(0, this.slotFor(instr.src1))
            this.encoder.loadXmmFromStack(1, this.slotFor(instr.src2))
            var sse_opcode = 0x58
            if opcode == MirOpcode.MoSub {
                sse_opcode = 0x5C
            } else if opcode == MirOpcode.MoMul {
                sse_opcode = 0x59
            } else if opcode == MirOpcode.MoDiv {
                sse_opcode = 0x5E
            }
            this.encoder.sseArith(sse_opcode, 0, 1)
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 0)
            return
        }
        /* 浮点比较：ucomisd 之后用无符号条件码 */
        if opcode == MirOpcode.MoCompare && instr.typeName == "float64" {
            this.encoder.loadXmmFromStack(0, this.slotFor(instr.src1))
            this.encoder.loadXmmFromStack(1, this.slotFor(instr.src2))
            this.encoder.ucomisd(0, 1)
            this.encoder.setcc(compare_float_condition_code(instr.intValue), REG_RAX)
            this.encoder.movzxReg8(REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoConvert {
            if instr.intValue == 0 {
                /* 整数 → 浮点 */
                this.loadTo(instr.src1, REG_RAX)
                this.encoder.intToFloat(0, REG_RAX)
                this.encoder.storeXmmToStack(this.slotFor(instr.dest), 0)
            } else if instr.intValue == 1 {
                /* 浮点 → 整数（截断） */
                this.encoder.loadXmmFromStack(0, this.slotFor(instr.src1))
                this.encoder.floatToInt(REG_RAX, 0)
                this.storeFrom(instr.dest, REG_RAX)
            } else {
                /* 整数 → String 对象（_itoa + strlen） */
                this.emitStringFromInt(instr)
            }
            return
        }
        if opcode == MirOpcode.MoMove {
            this.loadTo(instr.src1, REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoAdd {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.addRegReg(REG_RAX, REG_RCX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoSub {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.subRegReg(REG_RAX, REG_RCX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoMul {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.imulRegReg(REG_RAX, REG_RCX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoDiv {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.divReg(REG_RCX, false)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoMod {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.divReg(REG_RCX, true)
            this.encoder.movRegReg(REG_RAX, REG_RDX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoNeg {
            this.loadTo(instr.src1, REG_RAX)
            if instr.typeName == "float64" {
                /* 浮点取负 = 翻转符号位（-x == x ^ (1 << 63)） */
                this.encoder.movRegImm(REG_RCX, 1)
                this.encoder.shlRegImm(REG_RCX, 63)
                this.encoder.xorRegReg(REG_RAX, REG_RCX)
            } else {
                this.encoder.negReg(REG_RAX)
            }
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoBitNot {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.notReg(REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoBitAnd {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.andRegReg(REG_RAX, REG_RCX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoBitOr {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.orRegReg(REG_RAX, REG_RCX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoBitXor {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.xorRegReg(REG_RAX, REG_RCX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoShl {
            this.loadTo(instr.src1, REG_RAX)
            if instr.src2 >= 0 {
                this.loadTo(instr.src2, REG_RCX)
            } else {
                /* 强度削弱把移位量折成了立即数 */
                this.encoder.movRegImm(REG_RCX, instr.intValue)
            }
            this.encoder.shlRegCl(REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoShr {
            this.loadTo(instr.src1, REG_RAX)
            if instr.src2 >= 0 {
                this.loadTo(instr.src2, REG_RCX)
            } else {
                this.encoder.movRegImm(REG_RCX, instr.intValue)
            }
            this.encoder.sarRegCl(REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoLogicalNot {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.testRegReg(REG_RAX)
            this.encoder.setcc(CC_E, REG_RAX)
            this.encoder.movzxReg8(REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoCompare {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.cmpRegReg(REG_RAX, REG_RCX)
            this.encoder.setcc(compare_condition_code(instr.intValue), REG_RAX)
            this.encoder.movzxReg8(REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoCall {
            this.emitCall(instr)
            return
        }
        if opcode == MirOpcode.MoAddressOf {
            this.encoder.leaStack(REG_RAX, this.slotFor(instr.src1))
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoAddressOfGlobal {
            this.encoder.leaRipData(REG_RAX, instr.symbol)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoLoadIndirect {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 0)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoStoreIndirect {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 0)
            return
        }
        if opcode == MirOpcode.MoLoadGlobal {
            this.encoder.loadRegRipData(REG_RAX, instr.symbol)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoStoreGlobal {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.storeRegRipData(instr.symbol, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoNewObject {
            /* calloc(1, size)：零初始化对象块，字段默认值随后由 StoreField 写入 */
            this.encoder.movRegImm(REG_RCX, 1)
            this.encoder.movRegImm(REG_RDX, instr.intValue)
            this.emitObjAlloc(0)
            /* 对象头 [0] 写类 id：is/as 的类型判定据此比较 */
            this.encoder.movRegImm(REG_RCX, fnv1a_text(instr.className))
            this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 0)
            this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoIsInstance {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 0)
            this.encoder.movRegImm(REG_RCX, instr.intValue)
            this.encoder.cmpRegReg(REG_RAX, REG_RCX)
            this.encoder.setcc(CC_E, REG_RAX)
            this.encoder.movzxReg8(REG_RAX)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        /* 闭包对象：16 字节 {代码地址, 外层栈帧指针}。
         * 走裸块分配器（不是对象：+8 是外层帧指针，不能当引用计数用）。 */
        if opcode == MirOpcode.MoClosure {
            this.encoder.movRegImm(REG_RCX, 16)
            this.encoder.callSymbol(this.runtimeSymbol("rt_alloc"))
            this.storeFrom(instr.dest, REG_RAX)
            this.loadTo(instr.dest, REG_RAX)
            this.encoder.leaRipFunction(REG_RCX, instr.symbol)
            this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 0)
            this.encoder.storeRegToRegDisp(REG_RAX, REG_RBP, 8)
            return
        }
        /* 读捕获变量：[外层栈帧 + 槽偏移] */
        if opcode == MirOpcode.MoLoadFrameVar {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 8)
            this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, instr.intValue)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        /* 调用闭包值：代码地址在 [闭包+0]，闭包本身是隐含第 0 个实参 */
        if opcode == MirOpcode.MoCallIndirect {
            this.emitCallIndirect(instr)
            return
        }
        /* 原生数组：72 字节对象头 + calloc(len, esz) 的数据缓冲 */
        if opcode == MirOpcode.MoNewArray {
            this.emitNewArray(instr)
            return
        }
        /* 聚合值缓冲清零：rep stosb。
         * RDI 在寄存器分配池里（被调者保存寄存器），可能正存着某个 vreg，
         * 所以用完必须恢复；RCX/RAX 是易失暂存，可以直接用。 */
        if opcode == MirOpcode.MoZeroBytes {
            this.encoder.pushReg(REG_RDI)
            this.loadTo(instr.src1, REG_RDI)
            this.encoder.movRegImm(REG_RCX, instr.intValue)
            this.encoder.xorRegReg(REG_RAX, REG_RAX)
            this.encoder.repStosByte()
            this.encoder.popReg(REG_RDI)
            return
        }
        /* 聚合值整体拷贝（按值语义）：rep movsb（RDI/RSI 同样在分配池里，必须保存） */
        if opcode == MirOpcode.MoCopyBytes {
            this.encoder.pushReg(REG_RDI)
            this.encoder.pushReg(REG_RSI)
            this.loadTo(instr.src1, REG_RDI)
            this.loadTo(instr.src2, REG_RSI)
            this.encoder.movRegImm(REG_RCX, instr.intValue)
            this.encoder.repMovsByte()
            this.encoder.popReg(REG_RSI)
            this.encoder.popReg(REG_RDI)
            return
        }
        /* 裸内存分配（POD 结构体堆实例）：calloc(1, n) 返回零初始化的地址 */
        if opcode == MirOpcode.MoNewBytes {
            this.encoder.movRegImm(REG_RCX, 1)
            this.encoder.movRegImm(REG_RDX, instr.intValue)
            this.encoder.callImport("calloc")
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoFunctionAddress {
            this.encoder.leaRipFunction(REG_RAX, instr.symbol)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoStoreIndirectByte {
            this.loadTo(instr.src1, REG_RAX)
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.storeByteToRegDisp(REG_RAX, REG_RCX, 0)
            return
        }
        /* 原生数组下标读写：data(+48) + i*esz，按元素宽度紧凑访问 */
        if opcode == MirOpcode.MoArrayLoad {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
            this.loadTo(instr.src2, REG_RDX)
            if instr.intValue == 1 {
                this.encoder.addRegReg(REG_RCX, REG_RDX)
                this.encoder.loadByteFromRegDisp(REG_RAX, REG_RCX, 0)
            } else {
                this.encoder.shlRegImm(REG_RDX, element_shift(instr.intValue))
                this.encoder.addRegReg(REG_RCX, REG_RDX)
                /* 窄元素必须按实际宽度读：读 8 字节会把相邻元素一起读进来 */
                if instr.intValue == 2 {
                    this.encoder.loadWordFromRegDisp(REG_RAX, REG_RCX, 0)
                } else if instr.intValue == 4 {
                    this.encoder.loadDwordFromRegDisp(REG_RAX, REG_RCX, 0)
                } else {
                    this.encoder.loadRegFromRegDisp(REG_RAX, REG_RCX, 0)
                }
            }
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoArrayStore {
            this.loadTo(instr.src1, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
            this.loadTo(instr.src2, REG_RDX)
            if instr.intValue == 1 {
                this.encoder.addRegReg(REG_RCX, REG_RDX)
                this.loadTo(instr.arguments[0], REG_R8)
                this.encoder.storeByteToRegDisp(REG_RCX, REG_R8, 0)
            } else {
                this.encoder.shlRegImm(REG_RDX, element_shift(instr.intValue))
                this.encoder.addRegReg(REG_RCX, REG_RDX)
                this.loadTo(instr.arguments[0], REG_R8)
                /* 窄元素按实际宽度写：写 8 字节会踩坏后面的元素 */
                if instr.intValue == 2 {
                    this.encoder.storeWordToRegDisp(REG_RCX, REG_R8, 0)
                } else if instr.intValue == 4 {
                    this.encoder.storeDwordToRegDisp(REG_RCX, REG_R8, 0)
                } else {
                    this.encoder.storeRegToRegDisp(REG_RCX, REG_R8, 0)
                }
            }
            return
        }
        /* 指针宽度访存：地址在 src1，值在 dest / src2 */
        if opcode == MirOpcode.MoLoadIndirectWord {
            this.loadTo(instr.src1, REG_RCX)
            this.encoder.loadWordFromRegDisp(REG_RAX, REG_RCX, 0)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoLoadIndirectDword {
            this.loadTo(instr.src1, REG_RCX)
            this.encoder.loadDwordFromRegDisp(REG_RAX, REG_RCX, 0)
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoStoreIndirectWord {
            this.loadTo(instr.src1, REG_RCX)
            this.loadTo(instr.src2, REG_RAX)
            this.encoder.storeWordToRegDisp(REG_RCX, REG_RAX, 0)
            return
        }
        if opcode == MirOpcode.MoStoreIndirectDword {
            this.loadTo(instr.src1, REG_RCX)
            this.loadTo(instr.src2, REG_RAX)
            this.encoder.storeDwordToRegDisp(REG_RCX, REG_RAX, 0)
            return
        }
        if opcode == MirOpcode.MoLoadField {
            this.loadTo(instr.src1, REG_RAX)
            /* POD 字段可能比 8 字节窄：必须按真实宽度读，否则会读进相邻字段 */
            if instr.isFloatField && instr.elementWidth == 4 {
                this.encoder.loadFloat32FromRegDisp(0, REG_RAX, instr.intValue)
                this.encoder.convertFloat32ToFloat64(0, 0)
                this.encoder.storeXmmToStack(this.slotFor(instr.dest), 0)
                return
            }
            if instr.elementWidth == 1 {
                this.encoder.loadByteFromRegDisp(REG_RAX, REG_RAX, instr.intValue)
            } else if instr.elementWidth == 2 {
                this.encoder.loadWordFromRegDisp(REG_RAX, REG_RAX, instr.intValue)
            } else if instr.elementWidth == 4 {
                this.encoder.loadDwordFromRegDisp(REG_RAX, REG_RAX, instr.intValue)
            } else {
                this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, instr.intValue)
            }
            this.storeFrom(instr.dest, REG_RAX)
            return
        }
        if opcode == MirOpcode.MoStoreField {
            this.loadTo(instr.src1, REG_RAX)
            /* float32 字段：把双精度值转成单精度后再写 4 字节 */
            if instr.isFloatField && instr.elementWidth == 4 {
                this.encoder.loadXmmFromStack(0, this.slotFor(instr.src2))
                this.encoder.convertFloat64ToFloat32(0, 0)
                this.encoder.storeFloat32ToRegDisp(REG_RAX, 0, instr.intValue)
                return
            }
            this.loadTo(instr.src2, REG_RCX)
            if instr.elementWidth == 1 {
                this.encoder.storeByteToRegDisp(REG_RAX, REG_RCX, instr.intValue)
            } else if instr.elementWidth == 2 {
                this.encoder.storeWordToRegDisp(REG_RAX, REG_RCX, instr.intValue)
            } else if instr.elementWidth == 4 {
                this.encoder.storeDwordToRegDisp(REG_RAX, REG_RCX, instr.intValue)
            } else {
                this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, instr.intValue)
            }
            return
        }
        if opcode == MirOpcode.MoCallMethod {
            this.emitCall(instr)
            return
        }
        if opcode == MirOpcode.MoReturn {
            if instr.src1 >= 0 {
                this.loadTo(instr.src1, REG_RAX)
            } else {
                this.encoder.movRegImm(REG_RAX, 0)
            }
            this.encoder.epilogue(this.currentFrame)
            return
        }
        this.backendError("MIR 指令尚未实现编码：opcode=" + (string)opcode)
    }

    emitCall(instr: MirInstr) {
        if instr.symbol == "__builtin_print" || instr.symbol == "__builtin_println" {
            this.emitBuiltinPrint(instr)
            return
        }
        if instr.symbol == "__builtin_sqrt" {
            this.emitBuiltinSqrt(instr)
            return
        }
        if instr.symbol == "__builtin_fabs" {
            this.emitBuiltinFabs(instr)
            return
        }
        if instr.symbol == "__builtin_floor" {
            this.emitBuiltinRound(instr, 1)
            return
        }
        if instr.symbol == "__builtin_ceil" {
            this.emitBuiltinRound(instr, 2)
            return
        }
        if instr.symbol == "__builtin_round" {
            this.emitBuiltinHalfUp(instr)
            return
        }
        if instr.symbol == "__builtin_clamp" {
            this.emitBuiltinClamp(instr)
            return
        }
        if instr.symbol == "__builtin_exp" {
            this.emitBuiltinExp(instr)
            return
        }
        if instr.symbol == "__builtin_log" {
            this.emitBuiltinLog(instr)
            return
        }
        if instr.symbol == "__builtin_sin" {
            this.emitBuiltinSinCos(instr, 0)
            return
        }
        if instr.symbol == "__builtin_cos" {
            this.emitBuiltinSinCos(instr, 1)
            return
        }
        /* 前 4 个实参走寄存器，其余按 Win64 约定压到栈上（[rsp+32] 起）。 */
        var stack_count = instr.arguments.length - 4
        var stack_bytes = 0
        if stack_count > 0 {
            stack_bytes = align_up(stack_count * 8, 16)
            this.encoder.subRegImm(REG_RSP, stack_bytes)
            var stack_index = 4
            while stack_index < instr.arguments.length {
                this.loadTo(instr.arguments[stack_index], REG_RAX)
                this.encoder.storeRegToRegDisp(REG_RSP, REG_RAX,
                                              32 + (stack_index - 4) * 8)
                stack_index += 1
            }
        }
        var index = 0
        while index < instr.arguments.length && index < 4 {
            var argument_register = instr.arguments[index]
            var target_register = call_argument_register(index)
            this.loadTo(argument_register, target_register)
            index += 1
        }
        var import_name = ImportTable.resolveName(instr.symbol)
        if ImportTable.isImport(import_name) {
            this.encoder.callImport(import_name)
        } else {
            this.encoder.callSymbol(instr.symbol)
        }
        if stack_bytes > 0 {
            this.encoder.addRegImm(REG_RSP, stack_bytes)
        }
        if instr.dest >= 0 {
            this.storeFrom(instr.dest, REG_RAX)
        }
    }

    /* 间接调用闭包值：args[0] 是闭包对象，代码地址在 [闭包+0]。 */
    emitCallIndirect(instr: MirInstr) {
        if instr.arguments.length == 0 {
            this.backendError("闭包调用缺少闭包实参")
            return
        }
        var stack_count = instr.arguments.length - 4
        var stack_bytes = 0
        if stack_count > 0 {
            stack_bytes = align_up(stack_count * 8, 16)
            this.encoder.subRegImm(REG_RSP, stack_bytes)
            var stack_index = 4
            while stack_index < instr.arguments.length {
                this.loadTo(instr.arguments[stack_index], REG_RAX)
                this.encoder.storeRegToRegDisp(REG_RSP, REG_RAX,
                                              32 + (stack_index - 4) * 8)
                stack_index += 1
            }
        }
        var index = 0
        while index < instr.arguments.length && index < 4 {
            this.loadTo(instr.arguments[index], call_argument_register(index))
            index += 1
        }
        this.loadTo(instr.arguments[0], REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 0)
        this.encoder.callReg(REG_RAX)
        if stack_bytes > 0 {
            this.encoder.addRegImm(REG_RSP, stack_bytes)
        }
        if instr.dest >= 0 {
            this.storeFrom(instr.dest, REG_RAX)
        }
    }

    /* 原生数组：对象头（kind/len/cap/data/esz/etag）+ 紧凑数据缓冲。 */
    emitNewArray(instr: MirInstr) {
        /* 对象本体 72 字节 */
        this.encoder.movRegImm(REG_RCX, 1)
        this.encoder.movRegImm(REG_RDX, 72)
        this.emitObjAlloc(10)
        this.storeFrom(instr.dest, REG_RAX)
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 16, 10)
        this.encoder.storeImmToRegDisp(REG_RAX, 24, 10)
        this.loadTo(instr.src1, REG_RCX)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 32)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 40)
        this.encoder.storeImmToRegDisp(REG_RAX, 56, instr.intValue)
        var tag_value = 2
        if instr.src2 >= 0 {
            this.loadTo(instr.src2, REG_RCX)
            this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 64)
        } else {
            this.encoder.storeImmToRegDisp(REG_RAX, 64, tag_value)
        }
        /* 数据缓冲：rt_alloc(len * esz)（esz 是 2 的幂，用移位算总长）。
         * 注意 R8 是易失寄存器，分配之后必须重新从栈槽取回对象指针。 */
        this.loadTo(instr.src1, REG_RCX)
        if instr.intValue > 1 {
            this.encoder.shlRegImm(REG_RCX, element_shift(instr.intValue))
        }
        this.encoder.callSymbol(this.runtimeSymbol("rt_alloc"))
        this.loadTo(instr.dest, REG_RCX)
        this.encoder.storeRegToRegDisp(REG_RCX, REG_RAX, 48)
    }

    /* 内建开方：一条 SSE2 指令（sqrtsd）替代 math.sqrt 的 40 轮牛顿迭代。
     * 浮点 vreg 在 builder 里一律强制溢出，实参与结果都直接是栈槽，
     * 因此不需要走通用寄存器传参：xmm0 读槽 → 开方 → 写槽。 */
    emitBuiltinSqrt(instr: MirInstr) {
        var argument = 0
        if instr.arguments.length > 0 {
            argument = instr.arguments[0]
        }
        this.encoder.loadXmmFromStack(0, this.slotFor(argument))
        this.encoder.sqrtScalar(0, 0)
        if instr.dest >= 0 {
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 0)
        }
    }

    /* 内建 fabs：清符号位（andpd + 0x7FFF…FF 掩码），无分支也不改变 NaN。 */
    emitBuiltinFabs(instr: MirInstr) {
        this.encoder.loadXmmFromStack(0, this.slotFor(instr.arguments[0]))
        this.encoder.movRegImm(REG_RAX, 1)
        this.encoder.shlRegImm(REG_RAX, 63)
        this.encoder.notReg(REG_RAX)
        this.encoder.movqXmmReg(1, REG_RAX)
        this.encoder.andpd(0, 1)
        if instr.dest >= 0 {
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 0)
        }
    }

    /* 内建 floor / ceil：一条 SSE4.1 的 roundsd（mode 1=向下、2=向上）。
     * 与 YI 实现的差别只在 -0.0 的符号位（roundsd 保留，截断实现会丢掉）。 */
    emitBuiltinRound(instr: MirInstr, mode: int) {
        this.encoder.loadXmmFromStack(0, this.slotFor(instr.arguments[0]))
        this.encoder.roundsdScalar(0, 0, mode)
        if instr.dest >= 0 {
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 0)
        }
    }

    /* 内建 round：与 YI 实现完全一致（floor(v + 0.5)），只是把常量 0.5
     * 直接放在 xmm1 里，省掉一次函数调用。 */
    emitBuiltinHalfUp(instr: MirInstr) {
        this.encoder.loadXmmFromStack(0, this.slotFor(instr.arguments[0]))
        this.encoder.movRegImm(REG_RAX, 0x3FE0000000000000)
        this.encoder.movqXmmReg(1, REG_RAX)
        this.encoder.sseArith(0x58, 0, 1)
        this.encoder.roundsdScalar(0, 0, 1)
        if instr.dest >= 0 {
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 0)
        }
    }

    /* 内建 clamp(v, lo, hi)：maxsd + minsd 两条指令，顺序与 YI 实现一致
     * （先抬到 lo，再压到 hi）。 */
    emitBuiltinClamp(instr: MirInstr) {
        if instr.arguments.length < 3 {
            this.backendError("__builtin_clamp 缺少实参")
            return
        }
        this.encoder.loadXmmFromStack(0, this.slotFor(instr.arguments[0]))
        this.encoder.loadXmmFromStack(1, this.slotFor(instr.arguments[1]))
        this.encoder.maxScalar(0, 1)
        this.encoder.loadXmmFromStack(1, this.slotFor(instr.arguments[2]))
        this.encoder.minScalar(0, 1)
        if instr.dest >= 0 {
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 0)
        }
    }

    /* 装载 double 常量到指定 xmm：mov r11, imm64 + movq xmm, r11。
     * 不走数据段是为了不引入重定位；R11 是易失寄存器，代码生成从不把
     * 浮点 vreg 分配给它，因此可以随便当临时用。 */
    loadXmmConst(xmm: int, value: float64) {
        this.encoder.movRegImm(REG_R11, strconv.f64_bits(value))
        this.encoder.movqXmmReg(xmm, REG_R11)
    }

    /* 内建 exp：归约 n=round(x/ln2) + 12 项霍纳 + 位拼 2^n，
     * 与 modules/math 的算法同源，但全程在 xmm 里循环展开，没有调用/栈槽往返。 */
    emitBuiltinExp(instr: MirInstr) {
        this.encoder.loadXmmFromStack(0, this.slotFor(instr.arguments[0]))
        /* 饱和处理：上界钳到 exp 可表示的最大自变量，下界钳到次正规的下溢点 */
        this.loadXmmConst(1, 709.782712893384)
        this.encoder.minScalar(0, 1)
        this.loadXmmConst(1, -745.1332191019411)
        this.encoder.maxScalar(0, 1)
        this.encoder.movapdXmm(2, 0)
        this.loadXmmConst(1, 1.4426950408889634)
        this.encoder.sseArith(0x59, 2, 1)
        this.encoder.roundsdScalar(2, 2, 0)
        this.loadXmmConst(1, 1023.0)
        this.encoder.minScalar(2, 1)
        this.loadXmmConst(1, 0.6931471805599453)
        this.encoder.sseArith(0x59, 1, 2)
        this.encoder.sseArith(0x5C, 0, 1)
        /* 霍纳求 e^r：p = c12·r + c11 … + c1·r + 1.0（c1 再乘一次 r 得常数项） */
        this.loadXmmConst(1, 2.0876756987868099e-09)
        this.hornerStep(1, 0, 2.5052108385441719e-08)
        this.hornerStep(1, 0, 2.7557319223985891e-07)
        this.hornerStep(1, 0, 2.7557319223985889e-06)
        this.hornerStep(1, 0, 2.4801587301587301e-05)
        this.hornerStep(1, 0, 1.9841269841269841e-04)
        this.hornerStep(1, 0, 1.3888888888888889e-03)
        this.hornerStep(1, 0, 8.3333333333333332e-03)
        this.hornerStep(1, 0, 4.1666666666666664e-02)
        this.hornerStep(1, 0, 1.6666666666666666e-01)
        this.hornerStep(1, 0, 0.5)
        this.hornerStep(1, 0, 1.0)
        this.hornerStep(1, 0, 1.0)
        /* 2^n：拆成两个都在规格化范围内的因子（避免 2^1024 溢出 / 次正规） */
        this.encoder.floatToInt(REG_RAX, 2)
        this.encoder.movRegReg(REG_RCX, REG_RAX)
        this.encoder.sarRegImm(REG_RCX, 1)
        this.encoder.subRegReg(REG_RAX, REG_RCX)
        this.encoder.addRegImm(REG_RCX, 1023)
        this.encoder.shlRegImm(REG_RCX, 52)
        this.encoder.movqXmmReg(3, REG_RCX)
        this.encoder.addRegImm(REG_RAX, 1023)
        this.encoder.shlRegImm(REG_RAX, 52)
        this.encoder.movqXmmReg(4, REG_RAX)
        this.encoder.sseArith(0x59, 1, 3)
        this.encoder.sseArith(0x59, 1, 4)
        if instr.dest >= 0 {
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 1)
        }
    }

    /* p = p * r + c（r 在 xmm 里，c 是立即数常量） */
    hornerStep(p: int, r: int, c: float64) {
        this.encoder.sseArith(0x59, p, r)
        this.loadXmmConst(6, c)
        this.encoder.sseArith(0x58, p, 6)
    }

    /* 内建 log：位提取指数/尾数 → atanh 多项式 → k·ln2（高/低两段）。
     * 次正规输入走一次"放大 2^54 后重新提取"的分支。 */
    emitBuiltinLog(instr: MirInstr) {
        var skip_label = this.allocLabel()
        this.encoder.loadXmmFromStack(0, this.slotFor(instr.arguments[0]))
        this.encoder.movqRegXmm(REG_RAX, 0)
        this.encoder.movRegReg(REG_RCX, REG_RAX)
        this.encoder.shrRegImm(REG_RCX, 52)
        this.encoder.andRegImm(REG_RCX, 2047)
        this.encoder.movRegImm(REG_R8, 0)
        this.encoder.testReg(REG_RCX)
        this.encoder.jcc(CC_NE, skip_label)
        /* 次正规（指数位为 0）：乘 2^54 变成规格化数，指数补偿 -54 */
        this.loadXmmConst(1, 18014398509481984.0)
        this.encoder.sseArith(0x59, 0, 1)
        this.encoder.movqRegXmm(REG_RAX, 0)
        this.encoder.movRegReg(REG_RCX, REG_RAX)
        this.encoder.shrRegImm(REG_RCX, 52)
        this.encoder.andRegImm(REG_RCX, 2047)
        this.encoder.movRegImm(REG_R8, 54)
        this.emitter.labels.set(skip_label, this.emitter.position())
        /* m = (bits 的尾数位) | 1.0 的指数位 —— 把 x 归约到 [1,2) */
        this.encoder.movRegImm(REG_RDX, 4503599627370495)
        this.encoder.andRegReg(REG_RAX, REG_RDX)
        this.encoder.movRegImm(REG_RDX, 4607182418800017408)
        this.encoder.orRegReg(REG_RAX, REG_RDX)
        this.encoder.movqXmmReg(1, REG_RAX)
        this.loadXmmConst(7, 1.0)
        this.encoder.sseArith(0x5C, 1, 7)
        this.encoder.movapdXmm(2, 1)
        this.loadXmmConst(7, 2.0)
        this.encoder.sseArith(0x58, 2, 7)
        this.encoder.movapdXmm(3, 1)
        this.encoder.sseArith(0x5E, 3, 2)
        this.encoder.movapdXmm(4, 3)
        this.encoder.sseArith(0x59, 4, 3)
        this.encoder.movapdXmm(5, 4)
        this.encoder.sseArith(0x59, 5, 4)
        /* t1 = w*(Lg2 + w*(Lg4 + w*Lg6)) */
        this.loadXmmConst(7, 1.5313837699209373e-01)
        this.encoder.sseArith(0x59, 7, 5)
        this.loadXmmConst(6, 2.2222198432149784e-01)
        this.encoder.sseArith(0x58, 7, 6)
        this.encoder.sseArith(0x59, 7, 5)
        this.loadXmmConst(6, 3.9999999999409419e-01)
        this.encoder.sseArith(0x58, 7, 6)
        this.encoder.sseArith(0x59, 7, 5)
        /* t2 = z*(Lg1 + w*(Lg3 + w*(Lg5 + w*Lg7))) */
        this.loadXmmConst(0, 1.4798198605116586e-01)
        this.encoder.sseArith(0x59, 0, 5)
        this.loadXmmConst(6, 1.8183572161618050e-01)
        this.encoder.sseArith(0x58, 0, 6)
        this.encoder.sseArith(0x59, 0, 5)
        this.loadXmmConst(6, 2.8571428743662391e-01)
        this.encoder.sseArith(0x58, 0, 6)
        this.encoder.sseArith(0x59, 0, 5)
        this.loadXmmConst(6, 6.6666666666667351e-01)
        this.encoder.sseArith(0x58, 0, 6)
        this.encoder.sseArith(0x59, 0, 4)
        this.encoder.sseArith(0x58, 0, 7)
        /* hfsq = 0.5*f*f，s 在 xmm3 */
        this.loadXmmConst(5, 0.5)
        this.encoder.sseArith(0x59, 5, 1)
        this.encoder.sseArith(0x59, 5, 1)
        this.encoder.movapdXmm(6, 5)
        this.encoder.sseArith(0x58, 6, 0)
        this.encoder.sseArith(0x59, 6, 3)
        /* k = e - 1023 - 补偿；kd = (double)k */
        this.encoder.addRegImm(REG_RCX, -1023)
        this.encoder.subRegReg(REG_RCX, REG_R8)
        this.encoder.intToFloat(7, REG_RCX)
        this.loadXmmConst(2, 1.9082149292705877e-10)
        this.encoder.sseArith(0x59, 2, 7)
        this.encoder.sseArith(0x58, 6, 2)
        this.encoder.sseArith(0x5C, 5, 6)
        this.encoder.sseArith(0x5C, 5, 1)
        this.loadXmmConst(2, 6.9314718036912382e-01)
        this.encoder.sseArith(0x59, 2, 7)
        this.encoder.sseArith(0x5C, 2, 5)
        if instr.dest >= 0 {
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 2)
        }
    }

    /* 内建 sin / cos：π/2 归约 + sin/cos 两条多项式都算出来再按象限混合，
     * 全程无跳转（象限用整数位选值 + 符号位异或）。shift=0 是 sin，1 是 cos。 */
    emitBuiltinSinCos(instr: MirInstr, shift: int) {
        this.encoder.loadXmmFromStack(0, this.slotFor(instr.arguments[0]))
        this.loadXmmConst(1, 1.0e15)
        this.encoder.minScalar(0, 1)
        this.loadXmmConst(1, -1.0e15)
        this.encoder.maxScalar(0, 1)
        this.encoder.movapdXmm(2, 0)
        this.loadXmmConst(1, 0.6366197723675814)
        this.encoder.sseArith(0x59, 2, 1)
        this.encoder.roundsdScalar(2, 2, 0)
        this.loadXmmConst(1, 1.5707963267341256)
        this.encoder.sseArith(0x59, 1, 2)
        this.encoder.sseArith(0x5C, 0, 1)
        this.loadXmmConst(1, 6.0771005065061922e-11)
        this.encoder.sseArith(0x59, 1, 2)
        this.encoder.sseArith(0x5C, 0, 1)
        this.encoder.floatToInt(REG_RAX, 2)
        this.encoder.addRegImm(REG_RAX, shift)
        this.encoder.andRegImm(REG_RAX, 3)
        this.encoder.movapdXmm(4, 0)
        this.encoder.sseArith(0x59, 4, 0)
        /* sin(r) = r + r·z·P(z) */
        this.loadXmmConst(1, 1.5896909952115501e-10)
        this.hornerStep(1, 4, -2.5050760253406863e-08)
        this.hornerStep(1, 4, 2.7557313707070068e-06)
        this.hornerStep(1, 4, -1.9841269829857949e-04)
        this.hornerStep(1, 4, 8.3333333333224895e-03)
        this.hornerStep(1, 4, -1.6666666666666632e-01)
        this.encoder.movapdXmm(3, 0)
        this.encoder.sseArith(0x59, 3, 4)
        this.encoder.sseArith(0x59, 3, 1)
        this.encoder.sseArith(0x58, 3, 0)
        /* cos(r) = 1 - z/2 + z²·Q(z) */
        this.loadXmmConst(5, -1.1359647557788195e-11)
        this.hornerStep(5, 4, 2.0875723212981748e-09)
        this.hornerStep(5, 4, -2.7557314351390663e-07)
        this.hornerStep(5, 4, 2.4801587289476729e-05)
        this.hornerStep(5, 4, -1.3888888888874110e-03)
        this.hornerStep(5, 4, 4.1666666666666602e-02)
        this.encoder.movapdXmm(6, 4)
        this.encoder.sseArith(0x59, 6, 4)
        this.encoder.sseArith(0x59, 6, 5)
        this.loadXmmConst(1, 1.0)
        this.loadXmmConst(2, 0.5)
        this.encoder.sseArith(0x59, 2, 4)
        this.encoder.sseArith(0x5C, 1, 2)
        this.encoder.sseArith(0x58, 1, 6)
        /* 按象限混合：j 偶取 sin，j 奇取 cos；j≥2 再翻符号 */
        this.encoder.movRegReg(REG_RDX, REG_RAX)
        this.encoder.andRegImm(REG_RDX, 1)
        this.encoder.intToFloat(6, REG_RDX)
        this.encoder.movapdXmm(2, 1)
        this.encoder.sseArith(0x5C, 2, 3)
        this.encoder.sseArith(0x59, 2, 6)
        this.encoder.sseArith(0x58, 2, 3)
        this.encoder.movRegReg(REG_RDX, REG_RAX)
        this.encoder.andRegImm(REG_RDX, 2)
        this.encoder.shlRegImm(REG_RDX, 62)
        this.encoder.movqRegXmm(REG_RCX, 2)
        this.encoder.xorRegReg(REG_RCX, REG_RDX)
        this.encoder.movqXmmReg(2, REG_RCX)
        if instr.dest >= 0 {
            this.encoder.storeXmmToStack(this.slotFor(instr.dest), 2)
        }
    }


    /* 内建输出：逐个字符串 puts，空格分隔；println 末尾补换行。
     * 字符串在 MIR 里就是 C 字符串指针（ConstString 生成的数据标签）。 */
    emitBuiltinPrint(instr: MirInstr) {
        var index = 0
        while index < instr.arguments.length {
            if index > 0 {
                this.encoder.movRegImm(REG_RCX, 32)
                this.encoder.callImport("putchar")
            }
            this.loadTo(instr.arguments[index], REG_RCX)
            this.encoder.callImport("puts")
            index += 1
        }
        if instr.symbol == "__builtin_println" {
            this.encoder.movRegImm(REG_RCX, 10)
            this.encoder.callImport("putchar")
        }
        if instr.dest >= 0 {
            this.encoder.movRegImm(REG_RAX, 0)
            this.storeFrom(instr.dest, REG_RAX)
        }
    }

    /* 字符串字面量 → String 对象（24 字节头 + kind/len/cap/data，数据内联在 +56）。
     * 字面量是"常量对象"：按出现位置缓存进一个隐藏全局槽，只在首次求值时分配一次，
     * 之后直接复用；对象 rc 保持 0（静态对象，rt_retain/rt_release 都不计数）。
     * 若每次求值都新建一份，词法/语法分析里海量的字面量比较会把堆吃光。 */
    emitStringObject(instr: MirInstr) {
        var label = this.internString(instr.textValue)
        var length = instr.textValue.length
        this.encoder.movRegImm(REG_RCX, 1)
        this.encoder.movRegImm(REG_RDX, 57 + length)
        this.emitObjAlloc(0)
        this.storeFrom(instr.dest, REG_RAX)
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 24, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 32, length)
        this.encoder.storeImmToRegDisp(REG_RAX, 40, length)
        this.encoder.leaRegDisp(REG_RCX, REG_RAX, 56)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 48)
        this.encoder.leaRip(REG_RDX, label)
        this.encoder.movRegImm(REG_R8, length + 1)
        this.encoder.callImport("memcpy")
    }

    /* a + b（字符串）：新对象 + 两次 memcpy */
    emitStringConcat(instr: MirInstr) {
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 32)
        this.loadTo(instr.src2, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RCX, 32)
        this.encoder.addRegReg(REG_RAX, REG_RCX)
        this.storeFrom(instr.dest, REG_RAX)
        this.encoder.movRegImm(REG_RCX, 1)
        this.loadTo(instr.dest, REG_RDX)
        this.encoder.movRegImm(REG_RAX, 57)
        this.encoder.addRegReg(REG_RDX, REG_RAX)
        this.emitObjAlloc(0)
        this.storeFrom(instr.dest, REG_RAX)
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 24, 1)
        this.loadTo(instr.src1, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RCX, 32)
        this.loadTo(instr.src2, REG_RDX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RDX, 32)
        this.encoder.addRegReg(REG_RCX, REG_RDX)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 32)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 40)
        this.encoder.leaRegDisp(REG_RCX, REG_RAX, 56)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 48)
        this.loadTo(instr.src1, REG_RDX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RDX, 48)
        this.loadTo(instr.src1, REG_R8)
        this.encoder.loadRegFromRegDisp(REG_R8, REG_R8, 32)
        this.encoder.callImport("memcpy")
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 32)
        this.encoder.addRegReg(REG_RCX, REG_RAX)
        this.loadTo(instr.src2, REG_RDX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RDX, 48)
        this.loadTo(instr.src2, REG_R8)
        this.encoder.loadRegFromRegDisp(REG_R8, REG_R8, 32)
        this.encoder.callImport("memcpy")
    }

    /* int → String：_itoa 写入内联缓冲，再用 strlen 求长度 */
    emitStringFromInt(instr: MirInstr) {
        this.encoder.movRegImm(REG_RCX, 1)
        this.encoder.movRegImm(REG_RDX, 96)
        this.emitObjAlloc(0)
        this.storeFrom(instr.dest, REG_RAX)
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 24, 1)
        this.loadTo(instr.src1, REG_RCX)
        this.encoder.leaRegDisp(REG_RDX, REG_RAX, 56)
        this.encoder.movRegImm(REG_R8, 10)
        this.encoder.callImport("_i64toa")
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.leaRegDisp(REG_RDX, REG_RAX, 56)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RDX, 48)
        this.encoder.movRegReg(REG_RCX, REG_RDX)
        this.encoder.callImport("strlen")
        this.encoder.movRegReg(REG_RCX, REG_RAX)
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 32)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 40)
    }

    /* 数组字面量 → Vector 对象（kind@24/len@32/cap@40/data@48/esz@56/etag@64） */
    emitVectorLiteral(instr: MirInstr) {
        var element_count = instr.arguments.length
        this.encoder.movRegImm(REG_RCX, 1)
        this.encoder.movRegImm(REG_RDX, 72)
        this.emitObjAlloc(2)
        this.storeFrom(instr.dest, REG_RAX)
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 16, 2)
        this.encoder.storeImmToRegDisp(REG_RAX, 24, 2)
        this.encoder.storeImmToRegDisp(REG_RAX, 32, element_count)
        this.encoder.storeImmToRegDisp(REG_RAX, 40, element_count)
        this.encoder.storeImmToRegDisp(REG_RAX, 56, 16)
        this.encoder.storeImmToRegDisp(REG_RAX, 64, 0)
        this.encoder.movRegImm(REG_RCX, element_count)
        this.encoder.shlRegImm(REG_RCX, 4)
        this.encoder.callSymbol(this.runtimeSymbol("rt_alloc"))
        this.loadTo(instr.dest, REG_RCX)
        this.encoder.storeRegToRegDisp(REG_RCX, REG_RAX, 48)
        var element_index = 0
        while element_index < element_count {
            this.loadTo(instr.dest, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
            this.encoder.leaRegDisp(REG_RCX, REG_RDX, element_index * 16)
            this.encoder.storeImmToRegDisp(REG_RCX, 0, instr.intValue)
            this.loadTo(instr.arguments[element_index], REG_R8)
            this.encoder.storeRegToRegDisp(REG_RCX, REG_R8, 8)
            element_index += 1
        }
    }

    /* v[i]：data + i*16 + 8 取装箱 payload */
    emitVectorGet(instr: MirInstr) {
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
        this.loadTo(instr.src2, REG_RCX)
        this.encoder.shlRegImm(REG_RCX, 4)
        this.encoder.addRegReg(REG_RDX, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RDX, 8)
        this.storeFrom(instr.dest, REG_RAX)
    }

    /* v[i] = x：写 tag 与 payload */
    emitVectorSet(instr: MirInstr) {
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
        this.loadTo(instr.src2, REG_RCX)
        this.encoder.shlRegImm(REG_RCX, 4)
        this.encoder.addRegReg(REG_RDX, REG_RCX)
        this.encoder.storeImmToRegDisp(REG_RDX, 0, instr.intValue)
        if instr.arguments.length > 0 {
            this.loadTo(instr.arguments[0], REG_R8)
            this.encoder.storeRegToRegDisp(REG_RDX, REG_R8, 8)
        }
    }

    /* v.push(x)：容量不足时倍增扩容，然后追加元素 */
    emitVectorAdd(instr: MirInstr) {
        var double_label = this.allocLabel()
        var store_cap_label = this.allocLabel()
        var write_label = this.allocLabel()
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 32)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 40)
        this.encoder.cmpRegReg(REG_RCX, REG_RDX)
        this.encoder.jcc(CC_L, write_label)
        this.encoder.movRegReg(REG_R8, REG_RDX)
        this.encoder.testReg(REG_R8)
        this.encoder.jcc(CC_NE, double_label)
        this.encoder.movRegImm(REG_R8, 4)
        this.encoder.jmp(store_cap_label)
        this.emitter.bindLabel(double_label)
        this.encoder.shlRegImm(REG_R8, 1)
        this.emitter.bindLabel(store_cap_label)
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_R8, 40)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
        this.encoder.movRegReg(REG_RDX, REG_R8)
        this.encoder.shlRegImm(REG_RDX, 4)
        this.encoder.callSymbol(this.runtimeSymbol("rt_realloc"))
        this.loadTo(instr.src1, REG_RCX)
        this.encoder.storeRegToRegDisp(REG_RCX, REG_RAX, 48)
        this.emitter.bindLabel(write_label)
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 32)
        this.encoder.shlRegImm(REG_RCX, 4)
        this.encoder.addRegReg(REG_RDX, REG_RCX)
        this.encoder.storeImmToRegDisp(REG_RDX, 0, instr.intValue)
        if instr.arguments.length > 0 {
            this.loadTo(instr.arguments[0], REG_R8)
            this.encoder.storeRegToRegDisp(REG_RDX, REG_R8, 8)
        }
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 32)
        this.encoder.addRegImm(REG_RCX, 1)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 32)
    }

    /* ------------------------------ Map */

    /* new Map：24 字节头 + kind@24=3 / len@32=0 / cap@40=4096 / entries@48。
     * 条目表用 calloc 清零，"全 0 槽"就是空槽（key_tag = 0）。 */
    emitNewMap(instr: MirInstr) {
        this.encoder.movRegImm(REG_RCX, 1)
        this.encoder.movRegImm(REG_RDX, 56)
        this.emitObjAlloc(3)
        this.storeFrom(instr.dest, REG_RAX)
        this.loadTo(instr.dest, REG_RAX)
        this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 16, 3)
        this.encoder.storeImmToRegDisp(REG_RAX, 24, 3)
        this.encoder.storeImmToRegDisp(REG_RAX, 32, 0)
        this.encoder.storeImmToRegDisp(REG_RAX, 40, 4096)
        this.encoder.movRegImm(REG_RCX, 4096 * 32)
        this.encoder.callSymbol(this.runtimeSymbol("rt_alloc"))
        this.loadTo(instr.dest, REG_RCX)
        this.encoder.storeRegToRegDisp(REG_RCX, REG_RAX, 48)
    }

    /* 键的哈希值放进 rax：字符串键调用注入的 __runtime_str_hash，
     * 其它键（整数等）直接拿载荷当哈希。 */
    emitMapKeyHash(key_register: int, key_tag: int) {
        if key_tag == 5 {
            this.loadTo(key_register, REG_RCX)
            this.encoder.callSymbol("__runtime_str_hash")
            return
        }
        this.loadTo(key_register, REG_RAX)
    }

    /* 第 idx 条目的地址放进 r8：entries + idx * 32 */
    emitMapEntryPointer(map_register: int, idx_register: int) {
        this.loadTo(map_register, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_R8, REG_RAX, 48)
        this.loadTo(idx_register, REG_RCX)
        this.encoder.shlRegImm(REG_RCX, 5)
        this.encoder.addRegReg(REG_R8, REG_RCX)
    }

    /* 线性探测推进一格：idx = (idx + 1) & 4095 */
    emitMapAdvance(idx_register: int) {
        this.loadTo(idx_register, REG_RAX)
        this.encoder.addRegImm(REG_RAX, 1)
        this.encoder.andRegImm(REG_RAX, 4095)
        this.storeFrom(idx_register, REG_RAX)
    }

    /* 检查 r8 指向的槽：空槽跳 empty_label，键标签不同跳 mismatch_label，
     * 键标签相同则落下去比较键本身。 */
    emitMapSlotCheck(instr: MirInstr, empty_label: string, mismatch_label: string) {
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_R8, 0)
        this.encoder.testReg(REG_RAX)
        this.encoder.jcc(CC_E, empty_label)
        this.encoder.movRegImm(REG_RCX, instr.intValue)
        this.encoder.cmpRegReg(REG_RAX, REG_RCX)
        this.encoder.jcc(CC_NE, mismatch_label)
    }

    /* 比较 r8 条目里的键与查询键（instr.src2）：不相等跳 mismatch_label。
     * 字符串键走 strcmp（会破坏 rax/rcx/rdx/r8-r11，调用方需重算条目地址）。 */
    emitMapKeyCompare(instr: MirInstr, mismatch_label: string) {
        if instr.intValue == 5 {
            this.encoder.loadRegFromRegDisp(REG_RAX, REG_R8, 8)
            this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
            this.loadTo(instr.src2, REG_RAX)
            this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
            this.encoder.callImport("strcmp")
            this.encoder.movRegImm(REG_RCX, 0)
            this.encoder.cmpRegReg(REG_RAX, REG_RCX)
            this.encoder.jcc(CC_NE, mismatch_label)
            return
        }
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_R8, 8)
        this.loadTo(instr.src2, REG_RCX)
        this.encoder.cmpRegReg(REG_RAX, REG_RCX)
        this.encoder.jcc(CC_NE, mismatch_label)
    }

    /* m.set(k, v)：命中同键槽则覆盖值，遇到空槽则写入键值并 len++。
     * dest 是探测下标的暂存槽（寄存器分配保证它跨 strcmp 调用存活）。 */
    emitMapSet(instr: MirInstr) {
        var probe_label = this.allocLabel()
        var next_label = this.allocLabel()
        var insert_label = this.allocLabel()
        var done_label = this.allocLabel()
        var value_register = instr.arguments[0]
        var idx_register = instr.dest
        /* idx = hash(key) & 4095 */
        this.emitMapKeyHash(instr.src2, instr.intValue)
        this.encoder.andRegImm(REG_RAX, 4095)
        this.storeFrom(idx_register, REG_RAX)
        this.emitter.bindLabel(probe_label)
        this.emitMapEntryPointer(instr.src1, idx_register)
        this.emitMapSlotCheck(instr, insert_label, next_label)
        this.emitMapKeyCompare(instr, next_label)
        /* 命中：只覆盖值载荷（键标签与键保持不变） */
        this.emitMapEntryPointer(instr.src1, idx_register)
        this.loadTo(value_register, REG_RAX)
        this.encoder.storeRegToRegDisp(REG_R8, REG_RAX, 24)
        this.encoder.jmp(done_label)
        this.emitter.bindLabel(next_label)
        this.emitMapAdvance(idx_register)
        this.encoder.jmp(probe_label)
        this.emitter.bindLabel(insert_label)
        /* 空槽插入：此处没有调用，r8 仍是条目地址 */
        this.encoder.storeImmToRegDisp(REG_R8, 0, instr.intValue)
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.storeRegToRegDisp(REG_R8, REG_RAX, 8)
        /* 值标签固定写 2（整数载荷）：get/has 只读载荷，标签仅作元数据 */
        this.encoder.storeImmToRegDisp(REG_R8, 16, 2)
        this.loadTo(value_register, REG_RAX)
        this.encoder.storeRegToRegDisp(REG_R8, REG_RAX, 24)
        /* len++ */
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 32)
        this.encoder.addRegImm(REG_RCX, 1)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 32)
        this.emitter.bindLabel(done_label)
    }

    /* m.get(k) / m.has(k)：探测后把结果写回 dest。
     * want_flag 为真返回命中标志（1/0），否则返回值载荷（未命中返回 0）。 */
    emitMapLookup(instr: MirInstr, want_flag: bool) {
        var probe_label = this.allocLabel()
        var next_label = this.allocLabel()
        var not_found_label = this.allocLabel()
        var done_label = this.allocLabel()
        var idx_register = instr.dest
        this.emitMapKeyHash(instr.src2, instr.intValue)
        this.encoder.andRegImm(REG_RAX, 4095)
        this.storeFrom(idx_register, REG_RAX)
        this.emitter.bindLabel(probe_label)
        this.emitMapEntryPointer(instr.src1, idx_register)
        this.emitMapSlotCheck(instr, not_found_label, next_label)
        this.emitMapKeyCompare(instr, next_label)
        /* 命中 */
        if want_flag {
            this.encoder.movRegImm(REG_RAX, 1)
        } else {
            this.emitMapEntryPointer(instr.src1, idx_register)
            this.encoder.loadRegFromRegDisp(REG_RAX, REG_R8, 24)
        }
        this.encoder.jmp(done_label)
        this.emitter.bindLabel(next_label)
        this.emitMapAdvance(idx_register)
        this.encoder.jmp(probe_label)
        this.emitter.bindLabel(not_found_label)
        this.encoder.movRegImm(REG_RAX, 0)
        this.emitter.bindLabel(done_label)
        this.storeFrom(idx_register, REG_RAX)
    }

    /* ------------------------------ String 方法（内联展开） */

    /* 运行时包（runtime）里函数的符号名：codegen 直接按符号调用时必须与
     * mir_function_symbol 的命名规则一致（包前缀 + 函数名）。 */
    runtimeSymbol(name: string): string {
        return "_YI_F_runtime_" + name
    }

    /* 分配一个对象块（结果在 rax）。调用点沿用 calloc 的约定"总字节数在 RDX"，
     * 这里换成运行时分配器的参数次序 rt_obj_alloc(n, kind)（rcx=字节数、rdx=kind）。
     * 统一分配器后对象与 CRT malloc/calloc 彻底分开，后续 ARC 回收才有一致的块头。 */
    emitObjAlloc(kind: int) {
        this.encoder.movRegReg(REG_RCX, REG_RDX)
        this.encoder.movRegImm(REG_RDX, kind)
        this.encoder.callSymbol(this.runtimeSymbol("rt_obj_alloc"))
    }

    /* 分配一个长度 = length_register 的新 String 对象（结果在 rax）。
     * 长度先用 r10 中转：length_register 可能被寄存器分配放到 rcx/rdx 上，
     * 而 calloc 的两个实参正是 rcx/rdx。会破坏 rax/rcx/rdx/r8-r11。 */
    emitStringAllocation(length_register: int) {
        this.loadTo(length_register, REG_R10)
        this.encoder.movRegImm(REG_RCX, 1)
        this.encoder.movRegImm(REG_RDX, 57)
        this.encoder.addRegReg(REG_RDX, REG_R10)
        this.emitObjAlloc(0)
    }

    /* 把 object_register 指向的新块初始化成 String 头：
     * kind@24=1 / len@32 / cap@40 / data@48 = 对象 + 56（数据内联、calloc 已清零）。 */
    emitStringHeader(object_register: int, length_register: int) {
        this.loadTo(object_register, REG_RAX)
        this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 24, 1)
        this.loadTo(length_register, REG_RCX)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 32)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 40)
        this.encoder.leaRegDisp(REG_RCX, REG_RAX, 56)
        this.encoder.storeRegToRegDisp(REG_RAX, REG_RCX, 48)
    }

    /* dest = source[start, start+length)（越界裁剪由调用方完成）。
     * 内部走 calloc + memcpy，会破坏 rax/rcx/rdx/r8-r11。 */
    emitStringSlice(dest_register: int, source_register: int, start_register: int,
                    length_register: int) {
        this.emitStringAllocation(length_register)
        this.storeFrom(dest_register, REG_RAX)
        this.emitStringHeader(dest_register, length_register)
        /* memcpy(dst = 新对象 + 56, src = 源 data + start, n = length) */
        this.loadTo(source_register, REG_RDX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RDX, 48)
        this.loadTo(start_register, REG_RAX)
        this.encoder.addRegReg(REG_RDX, REG_RAX)
        this.loadTo(dest_register, REG_RCX)
        this.encoder.addRegImm(REG_RCX, 56)
        this.loadTo(length_register, REG_R8)
        this.encoder.callImport("memcpy")
    }

    /* rax = (reg == 0) ? 1 : 0（strcmp/strncmp 结果归一化成布尔）。破坏 rcx。 */
    emitStringZeroTest(reg: int) {
        this.encoder.movRegImm(REG_RCX, 0)
        this.encoder.cmpRegReg(reg, REG_RCX)
        this.encoder.setcc(CC_E, reg)
        this.encoder.movzxReg8(reg)
    }

    /* charCodeAt(i)：dest = data[i]，越界返回 -1（与 runtime.String.charCodeAt 一致） */
    emitStringCharCodeAt(instr: MirInstr) {
        var out_of_range = this.allocLabel()
        var done_label = this.allocLabel()
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 32)   /* len */
        this.loadTo(instr.src2, REG_RDX)                        /* i */
        this.encoder.movRegImm(REG_R8, 0)
        this.encoder.cmpRegReg(REG_RDX, REG_R8)
        this.encoder.jcc(CC_L, out_of_range)
        this.encoder.cmpRegReg(REG_RDX, REG_RCX)
        this.encoder.jcc(CC_GE, out_of_range)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 48)   /* data */
        this.encoder.addRegReg(REG_RAX, REG_RDX)
        this.encoder.loadByteFromRegDisp(REG_RAX, REG_RAX, 0)
        this.encoder.jmp(done_label)
        this.emitter.bindLabel(out_of_range)
        this.encoder.movRegImm(REG_RAX, -1)
        this.emitter.bindLabel(done_label)
        this.storeFrom(instr.dest, REG_RAX)
    }

    /* substring(start, len)：按 runtime.String 的语义裁剪后截取一段新字符串 */
    emitStringSubstring(instr: MirInstr) {
        var start_scratch = instr.arguments[1]
        var length_scratch = instr.arguments[2]
        var start_nonnegative = this.allocLabel()
        var start_ready = this.allocLabel()
        var length_nonnegative = this.allocLabel()
        var length_ready = this.allocLabel()
        /* 起点裁剪：负数按 0，超过长度按长度 */
        this.loadTo(instr.src2, REG_RDX)
        this.encoder.movRegImm(REG_RAX, 0)
        this.encoder.cmpRegReg(REG_RDX, REG_RAX)
        this.encoder.jcc(CC_GE, start_nonnegative)
        this.encoder.movRegReg(REG_RDX, REG_RAX)
        this.emitter.bindLabel(start_nonnegative)
        this.loadTo(instr.src1, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RCX, 32)   /* rcx = len */
        this.encoder.cmpRegReg(REG_RDX, REG_RCX)
        this.encoder.jcc(CC_LE, start_ready)
        this.encoder.movRegReg(REG_RDX, REG_RCX)
        this.emitter.bindLabel(start_ready)
        this.storeFrom(start_scratch, REG_RDX)
        /* 长度裁剪：负数或越界时取到串尾 */
        this.loadTo(instr.arguments[0], REG_R8)
        this.encoder.movRegImm(REG_RAX, 0)
        this.encoder.cmpRegReg(REG_R8, REG_RAX)
        this.encoder.jcc(CC_GE, length_nonnegative)
        this.encoder.movRegReg(REG_R8, REG_RCX)
        this.encoder.subRegReg(REG_R8, REG_RDX)
        this.emitter.bindLabel(length_nonnegative)
        this.encoder.movRegReg(REG_R9, REG_RDX)
        this.encoder.addRegReg(REG_R9, REG_R8)
        this.encoder.cmpRegReg(REG_R9, REG_RCX)
        this.encoder.jcc(CC_LE, length_ready)
        this.encoder.movRegReg(REG_R8, REG_RCX)
        this.encoder.subRegReg(REG_R8, REG_RDX)
        this.emitter.bindLabel(length_ready)
        this.storeFrom(length_scratch, REG_R8)
        this.emitStringSlice(instr.dest, instr.src1, start_scratch, length_scratch)
    }

    /* indexOf(sub)：strstr 命中返回字节偏移，否则 -1（子串为空时返回 0） */
    emitStringIndexOf(instr: MirInstr) {
        var found_label = this.allocLabel()
        var done_label = this.allocLabel()
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
        this.encoder.callImport("strstr")
        this.encoder.movRegImm(REG_RCX, 0)
        this.encoder.cmpRegReg(REG_RAX, REG_RCX)
        this.encoder.jcc(CC_NE, found_label)
        this.encoder.movRegImm(REG_RAX, -1)
        this.encoder.jmp(done_label)
        this.emitter.bindLabel(found_label)
        /* 命中：偏移 = 命中指针 - data（callImport 之后必须重新加载 data） */
        this.loadTo(instr.src1, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RCX, 48)
        this.encoder.subRegReg(REG_RAX, REG_RCX)
        this.emitter.bindLabel(done_label)
        this.storeFrom(instr.dest, REG_RAX)
    }

    /* equals(other)：内容比较（strcmp == 0） */
    emitStringEquals(instr: MirInstr) {
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
        this.encoder.callImport("strcmp")
        this.emitStringZeroTest(REG_RAX)
        this.storeFrom(instr.dest, REG_RAX)
    }

    /* startsWith(prefix)：长度不足直接 false，否则 strncmp(前缀长度) */
    emitStringStartsWith(instr: MirInstr) {
        var too_long = this.allocLabel()
        var done_label = this.allocLabel()
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 32)   /* m = 前缀长度 */
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 32)   /* n = 自身长度 */
        this.encoder.cmpRegReg(REG_RCX, REG_RDX)
        this.encoder.jcc(CC_G, too_long)
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_R8, REG_RAX, 32)   /* strncmp 的 n */
        this.encoder.callImport("strncmp")
        this.emitStringZeroTest(REG_RAX)
        this.encoder.jmp(done_label)
        this.emitter.bindLabel(too_long)
        this.encoder.movRegImm(REG_RAX, 0)
        this.emitter.bindLabel(done_label)
        this.storeFrom(instr.dest, REG_RAX)
    }

    /* endsWith(suffix)：长度不足直接 false，否则 strcmp(data + (n - m), 后缀) */
    emitStringEndsWith(instr: MirInstr) {
        var too_long = this.allocLabel()
        var done_label = this.allocLabel()
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 32)   /* n */
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 32)   /* m */
        this.encoder.cmpRegReg(REG_RDX, REG_RCX)
        this.encoder.jcc(CC_G, too_long)
        /* rcx = 偏移 = n - m；第一个实参 = data + 偏移 */
        this.encoder.subRegReg(REG_RCX, REG_RDX)
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 48)
        this.encoder.addRegReg(REG_RAX, REG_RCX)
        this.encoder.movRegReg(REG_RCX, REG_RAX)
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 48)
        this.encoder.callImport("strcmp")
        this.emitStringZeroTest(REG_RAX)
        this.encoder.jmp(done_label)
        this.emitter.bindLabel(too_long)
        this.encoder.movRegImm(REG_RAX, 0)
        this.emitter.bindLabel(done_label)
        this.storeFrom(instr.dest, REG_RAX)
    }

    /* 若 byte_reg 是空白字节（' ' / '\t' / '\n' / '\r'）跳到 space_label。
     * 破坏 r11（常量暂存）。 */
    emitJumpIfSpace(byte_reg: int, space_label: string) {
        this.encoder.movRegImm(REG_R11, 32)
        this.encoder.cmpRegReg(byte_reg, REG_R11)
        this.encoder.jcc(CC_E, space_label)
        this.encoder.movRegImm(REG_R11, 9)
        this.encoder.cmpRegReg(byte_reg, REG_R11)
        this.encoder.jcc(CC_E, space_label)
        this.encoder.movRegImm(REG_R11, 10)
        this.encoder.cmpRegReg(byte_reg, REG_R11)
        this.encoder.jcc(CC_E, space_label)
        this.encoder.movRegImm(REG_R11, 13)
        this.encoder.cmpRegReg(byte_reg, REG_R11)
        this.encoder.jcc(CC_E, space_label)
    }

    /* 从 pos 向后跳过首部空白。破坏 rax/r9/r11（data 与 len 寄存器保持不变）。 */
    emitSkipSpaceForward(data_reg: int, len_reg: int, pos_reg: int) {
        var loop_label = this.allocLabel()
        var advance_label = this.allocLabel()
        var done_label = this.allocLabel()
        this.emitter.bindLabel(loop_label)
        this.encoder.cmpRegReg(pos_reg, len_reg)
        this.encoder.jcc(CC_GE, done_label)
        this.encoder.movRegReg(REG_R9, data_reg)
        this.encoder.addRegReg(REG_R9, pos_reg)
        this.encoder.loadByteFromRegDisp(REG_RAX, REG_R9, 0)
        this.emitJumpIfSpace(REG_RAX, advance_label)
        this.encoder.jmp(done_label)
        this.emitter.bindLabel(advance_label)
        this.encoder.addRegImm(pos_reg, 1)
        this.encoder.jmp(loop_label)
        this.emitter.bindLabel(done_label)
    }

    /* 从 end 向前跳过尾部空白（end 是"保留区间"的右端，不含）。破坏 rax/r9/r11。 */
    emitSkipSpaceBackward(data_reg: int, start_reg: int, end_reg: int) {
        var loop_label = this.allocLabel()
        var retreat_label = this.allocLabel()
        var done_label = this.allocLabel()
        this.emitter.bindLabel(loop_label)
        this.encoder.cmpRegReg(end_reg, start_reg)
        this.encoder.jcc(CC_LE, done_label)
        this.encoder.movRegReg(REG_R9, data_reg)
        this.encoder.addRegReg(REG_R9, end_reg)
        this.encoder.addRegImm(REG_R9, -1)
        this.encoder.loadByteFromRegDisp(REG_RAX, REG_R9, 0)
        this.emitJumpIfSpace(REG_RAX, retreat_label)
        this.encoder.jmp(done_label)
        this.emitter.bindLabel(retreat_label)
        this.encoder.addRegImm(end_reg, -1)
        this.encoder.jmp(loop_label)
        this.emitter.bindLabel(done_label)
    }

    /* trim()：跳过首尾空白后截取一段新字符串 */
    emitStringTrim(instr: MirInstr) {
        var start_scratch = instr.arguments[0]
        var length_scratch = instr.arguments[1]
        /* rcx = data，rdx = len，r8 = start，r10 = end */
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 48)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RAX, 32)
        this.encoder.movRegImm(REG_R8, 0)
        this.emitSkipSpaceForward(REG_RCX, REG_RDX, REG_R8)
        this.encoder.movRegReg(REG_R10, REG_RDX)
        this.emitSkipSpaceBackward(REG_RCX, REG_R8, REG_R10)
        /* 长度 = end - start */
        this.encoder.movRegReg(REG_R11, REG_R10)
        this.encoder.subRegReg(REG_R11, REG_R8)
        this.storeFrom(start_scratch, REG_R8)
        this.storeFrom(length_scratch, REG_R11)
        this.emitStringSlice(instr.dest, instr.src1, start_scratch, length_scratch)
    }

    /* toUpperCase / toLowerCase：逐字节 ±32（仅 ASCII 字母），返回新字符串。
     * 暂存槽 arguments[0] 保存长度（calloc 之后还要用）。 */
    emitStringChangeCase(instr: MirInstr, upper: bool) {
        var length_scratch = instr.arguments[0]
        var loop_label = this.allocLabel()
        var store_label = this.allocLabel()
        var done_label = this.allocLabel()
        /* 先分配新对象（calloc 会破坏实参寄存器，源数据在分配后重新加载） */
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RAX, 32)
        this.storeFrom(length_scratch, REG_RCX)
        this.emitStringAllocation(length_scratch)
        this.storeFrom(instr.dest, REG_RAX)
        this.emitStringHeader(instr.dest, length_scratch)
        /* rdx = 目标 data，rcx = 源 data，r8 = len，r9 = i，r10 = 当前字节 */
        this.loadTo(instr.dest, REG_RDX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RDX, 48)
        this.loadTo(instr.src1, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RCX, 48)
        this.loadTo(length_scratch, REG_R8)
        this.encoder.movRegImm(REG_R9, 0)
        this.emitter.bindLabel(loop_label)
        this.encoder.cmpRegReg(REG_R9, REG_R8)
        this.encoder.jcc(CC_GE, done_label)
        this.encoder.movRegReg(REG_R11, REG_RCX)
        this.encoder.addRegReg(REG_R11, REG_R9)
        this.encoder.loadByteFromRegDisp(REG_R10, REG_R11, 0)
        /* 只有 ASCII 字母参与转换 */
        if upper {
            this.encoder.movRegImm(REG_R11, 97)          /* 'a' */
            this.encoder.cmpRegReg(REG_R10, REG_R11)
            this.encoder.jcc(CC_L, store_label)
            this.encoder.movRegImm(REG_R11, 122)         /* 'z' */
            this.encoder.cmpRegReg(REG_R10, REG_R11)
            this.encoder.jcc(CC_G, store_label)
            this.encoder.addRegImm(REG_R10, -32)
        } else {
            this.encoder.movRegImm(REG_R11, 65)          /* 'A' */
            this.encoder.cmpRegReg(REG_R10, REG_R11)
            this.encoder.jcc(CC_L, store_label)
            this.encoder.movRegImm(REG_R11, 90)          /* 'Z' */
            this.encoder.cmpRegReg(REG_R10, REG_R11)
            this.encoder.jcc(CC_G, store_label)
            this.encoder.addRegImm(REG_R10, 32)
        }
        this.emitter.bindLabel(store_label)
        this.encoder.movRegReg(REG_R11, REG_RDX)
        this.encoder.addRegReg(REG_R11, REG_R9)
        this.encoder.storeByteToRegDisp(REG_R11, REG_R10, 0)
        this.encoder.addRegImm(REG_R9, 1)
        this.encoder.jmp(loop_label)
        this.emitter.bindLabel(done_label)
    }

    /* 空 Vector<string>：kind@24=2 / len@32=0 / cap@40=4 / esz@56=16 / etag@64=5 /
     * data@48 = calloc(4, 16)。容量先给 4，后续 add 走通用的倍增扩容。 */
    emitEmptyStringVector(dest_register: int) {
        this.encoder.movRegImm(REG_RCX, 1)
        this.encoder.movRegImm(REG_RDX, 72)
        this.emitObjAlloc(2)
        this.storeFrom(dest_register, REG_RAX)
        this.loadTo(dest_register, REG_RAX)
        this.encoder.storeImmToRegDisp(REG_RAX, 8, 1)
        this.encoder.storeImmToRegDisp(REG_RAX, 16, 2)
        this.encoder.storeImmToRegDisp(REG_RAX, 24, 2)
        this.encoder.storeImmToRegDisp(REG_RAX, 32, 0)
        this.encoder.storeImmToRegDisp(REG_RAX, 40, 4)
        this.encoder.storeImmToRegDisp(REG_RAX, 56, 16)
        this.encoder.storeImmToRegDisp(REG_RAX, 64, 5)
        this.encoder.movRegImm(REG_RCX, 4 * 16)
        this.encoder.callSymbol(this.runtimeSymbol("rt_alloc"))
        this.loadTo(dest_register, REG_RCX)
        this.encoder.storeRegToRegDisp(REG_RCX, REG_RAX, 48)
    }

    /* 往 Vector<string> 追加一个字符串引用：元素 16 字节，tag@0=5 + 载荷@8。
     * 直接复用 Vector.add 的扩容+写入序列，保证布局与运行时 Vector 一致。 */
    emitStringVectorAppend(vector_register: int, value_register: int) {
        var append = MirInstr.make(MirOpcode.MoVectorAdd)
        append.src1 = vector_register
        append.intValue = 5
        append.arguments.push(value_register)
        this.emitVectorAdd(append)
    }

    /* split(sep)：逐段截取新字符串并追加进结果 Vector<string>。
     * 暂存槽：arguments[0]=下标 i，arguments[1]=段首 last，
     *         arguments[2]=新段，arguments[3]=段长度。 */
    emitStringSplit(instr: MirInstr) {
        var index_scratch = instr.arguments[0]
        var start_scratch = instr.arguments[1]
        var segment_scratch = instr.arguments[2]
        var length_scratch = instr.arguments[3]
        var prepare_label = this.allocLabel()
        var loop_label = this.allocLabel()
        var tail_label = this.allocLabel()
        var done_label = this.allocLabel()
        this.emitEmptyStringVector(instr.dest)
        /* i = 0，last = 0 */
        this.encoder.movRegImm(REG_RAX, 0)
        this.storeFrom(index_scratch, REG_RAX)
        this.storeFrom(start_scratch, REG_RAX)
        /* 分隔符为空：整串作为唯一一段（与 runtime.String.split 一致） */
        this.loadTo(instr.src2, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 32)
        this.encoder.testReg(REG_RAX)
        this.encoder.jcc(CC_NE, loop_label)
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 32)
        this.storeFrom(length_scratch, REG_RAX)
        this.emitStringSlice(segment_scratch, instr.src1, index_scratch, length_scratch)
        this.emitStringVectorAppend(instr.dest, segment_scratch)
        this.encoder.jmp(done_label)
        /* 循环条件：i + m > n 说明没有更多分隔符，跳去收尾 */
        this.emitter.bindLabel(loop_label)
        this.loadTo(index_scratch, REG_RAX)
        this.loadTo(instr.src2, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RCX, 32)
        this.encoder.addRegReg(REG_RAX, REG_RCX)
        this.loadTo(instr.src1, REG_RDX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RDX, 32)
        this.encoder.cmpRegReg(REG_RAX, REG_RDX)
        this.encoder.jcc(CC_G, tail_label)
        /* strncmp(s.data + i, sep.data, m)：相等说明此处命中分隔符 */
        this.loadTo(instr.src1, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RCX, 48)
        this.loadTo(index_scratch, REG_RAX)
        this.encoder.addRegReg(REG_RCX, REG_RAX)
        this.loadTo(instr.src2, REG_RDX)
        this.encoder.loadRegFromRegDisp(REG_RDX, REG_RDX, 48)
        this.loadTo(instr.src2, REG_R8)
        this.encoder.loadRegFromRegDisp(REG_R8, REG_R8, 32)
        this.encoder.callImport("strncmp")
        this.emitStringZeroTest(REG_RAX)
        this.encoder.testReg(REG_RAX)
        this.encoder.jcc(CC_NE, prepare_label)
        /* 未命中：下标前进一格继续找 */
        this.loadTo(index_scratch, REG_RAX)
        this.encoder.addRegImm(REG_RAX, 1)
        this.storeFrom(index_scratch, REG_RAX)
        this.encoder.jmp(loop_label)
        /* 命中：截取 [last, i) 一段，然后 i += m、last = i */
        this.emitter.bindLabel(prepare_label)
        this.loadTo(index_scratch, REG_RAX)
        this.loadTo(start_scratch, REG_RCX)
        this.encoder.subRegReg(REG_RAX, REG_RCX)
        this.storeFrom(length_scratch, REG_RAX)
        this.emitStringSlice(segment_scratch, instr.src1, start_scratch, length_scratch)
        this.emitStringVectorAppend(instr.dest, segment_scratch)
        this.loadTo(index_scratch, REG_RAX)
        this.loadTo(instr.src2, REG_RCX)
        this.encoder.loadRegFromRegDisp(REG_RCX, REG_RCX, 32)
        this.encoder.addRegReg(REG_RAX, REG_RCX)
        this.storeFrom(index_scratch, REG_RAX)
        this.storeFrom(start_scratch, REG_RAX)
        this.encoder.jmp(loop_label)
        /* 收尾：最后一段 [last, n) */
        this.emitter.bindLabel(tail_label)
        this.loadTo(instr.src1, REG_RAX)
        this.encoder.loadRegFromRegDisp(REG_RAX, REG_RAX, 32)
        this.loadTo(start_scratch, REG_RCX)
        this.encoder.subRegReg(REG_RAX, REG_RCX)
        this.storeFrom(length_scratch, REG_RAX)
        this.emitStringSlice(segment_scratch, instr.src1, start_scratch, length_scratch)
        this.emitStringVectorAppend(instr.dest, segment_scratch)
        this.emitter.bindLabel(done_label)
    }

    /* ------------------------------ 数据 */

    /* 字符串常量进 .rdata：同内容去重，返回数据标签。 */
    internString(text: string): string {
        if this.stringCache.has(text) {
            return this.stringCache[text]
        }
        this.dataCounter += 1
        var label = this.labelPrefix + "str_" + (string)this.dataCounter
        this.dataEmitter.bindLabel(label)
        var index = 0
        while index < text.length {
            this.dataEmitter.emitByte(text.charCodeAt(index))
            index += 1
        }
        this.dataEmitter.emitByte(0)
        this.stringCache.set(text, label)
        return label
    }

    /* ---------------------------------------------------------------- 入口 */

    /* 生成 PE 入口桩：call inits; call args; call main; mov ecx,eax; call ExitProcess */
    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int {
        var offset = this.emitter.position()        /* sub rsp, 40（影子空间 + 16 字节对齐） */
        this.encoder.emitRex(1, 0, REG_RSP)
        this.encoder.emitByte(0x81)
        this.encoder.emitModRm(3, 5, REG_RSP)
        this.emitter.emitInt32(40)
        /* 关闭"字段回收"：y2 的对象头 [0] 是类 id 哈希，不是类型描述符指针，
         * 运行时按描述符 +72 读字段回收表会解引用非法地址。必须在 main
         * （它开头会调 rt_enable_field_release）之前钉住开关。 */
        this.encoder.callSymbol(this.runtimeSymbol("rt_disable_field_release"))
        /* 模块级初始化函数（function init()）：在任何用户代码前运行，

         * 用于设置编码器寄存器常量等全局状态。必须先于 main 调用，
         * 否则这些全局保持默认 0，生成的机器码会全部错编成 rax。 */
        for init_name in init_names {
            this.encoder.callSymbol(init_name)
        }
        /* 解析命令行写入 g_argc/g_argv（没有 os.plat_args 的平台跳过） */
        if args_symbol.length > 0 {
            this.encoder.callSymbol(args_symbol)
        }
        this.encoder.callSymbol(main_symbol)
        /* mov rcx, rax（ExitProcess 取低 32 位 ecx） */
        this.encoder.movRegReg(REG_RCX, REG_RAX)
        this.encoder.callImport("ExitProcess")
        /* 兜底死循环：jmp $ */
        var loop_label = "entry_spin"
        this.emitter.bindLabel(loop_label)
        this.encoder.jmp(loop_label)
        this.entryStubOffset = offset
        return offset
    }

    resolveLocalLabels() {
        this.emitter.resolveLocalLabels()
    }
}

/* 比较码 → x86 条件码 */
export function compare_condition_code(compare_code: int): int {
    if compare_code == MirCompareOp.McEq {
        return CC_E
    }
    if compare_code == MirCompareOp.McNe {
        return CC_NE
    }
    if compare_code == MirCompareOp.McLt {
        return CC_L
    }
    if compare_code == MirCompareOp.McLe {
        return CC_LE
    }
    if compare_code == MirCompareOp.McGt {
        return CC_G
    }
    if compare_code == MirCompareOp.McGe {
        return CC_GE
    }
    return CC_E
}

/* 浮点比较码 → 无符号条件码（ucomisd 只设置 CF/ZF，禁用有符号条件码） */
export function compare_float_condition_code(compare_code: int): int {
    if compare_code == MirCompareOp.McEq {
        return CC_E
    }
    if compare_code == MirCompareOp.McNe {
        return CC_NE
    }
    if compare_code == MirCompareOp.McLt {
        return 0x2
    }
    if compare_code == MirCompareOp.McLe {
        return 0x6
    }
    if compare_code == MirCompareOp.McGt {
        return 0x7
    }
    if compare_code == MirCompareOp.McGe {
        return 0x3
    }
    return CC_E
}

/* Win64 前 4 个整数实参寄存器 */
/* vreg 的栈槽偏移：序言保存了 7 个被调者寄存器（rbp-8..rbp-56），
 * 溢出槽从 rbp-64 开始。闭包捕获外层变量时 MIR 阶段也要用同一套偏移。 */
export function stack_slot_offset(register: int): int {
    return -(56 + 8 * (register + 1))
}

/* 元素宽度 → 移位数（1→0、2→1、4→2、8→3）。 */
export function element_shift(element_size: int): int {
    if element_size <= 1 {
        return 0
    }
    if element_size == 2 {
        return 1
    }
    if element_size == 4 {
        return 2
    }
    return 3
}

export function call_argument_register(index: int): int {    if index == 0 {
        return REG_RCX
    }
    if index == 1 {
        return REG_RDX
    }
    if index == 2 {
        return REG_R8
    }
    return REG_R9
}
