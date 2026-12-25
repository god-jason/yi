// ============================================================================
// compiler / backend —— loongarch（LoongArch64，小端）代码生成器
//
// 与 riscv 后端同构（都是 64 位、8 字节槽、三操作数 RISC），差异主要有三点：
//   * LoongArch 没有分支延迟槽，条件分支直接带 16 位相对偏移（单位是字）；
//   * 无条件跳转/调用用 26 位相对偏移（b / bl），单位也是字；
//   * 取符号地址用 pcalau12i + addi.d（%pc_hi20 / %pc_lo12），偏移相对"页基址"，
//     因此写盘时按 (S - (P & ~0xFFF)) 折算高 20 位与低 12 位。
//
// 栈帧（frame = 两个槽存 ra/fp + 局部槽，向上对齐到 16）：
//      addi.d sp, sp, -frame
//      st.d   ra, sp, frame-8
//      st.d   fp, sp, frame-16
//      addi.d fp, sp, frame-16
//   槽位相对 fp 向下排：槽 n 在 fp - 8*(n+1)；
//   尾声：ld.d 还原 ra/fp → addi.d sp, sp, frame → jirl zero, ra, 0。
//
// 输出两种形态：ET_REL 目标文件（EM_LOONGARCH）与 ET_EXEC 静态可执行文件
// （单 PT_LOAD，基址 0x10000，重定位在写盘前算成立即数写死）。
// ============================================================================

import "backend" { ByteEmitter, MirCodeGenerator }
import "linker" { PeBuffer }
import "mir" { MirCompareOp, MirFunction, MirInstr, MirOpcode }
import "semantic" { SemanticContext, align_up }

import "fs"
import "strconv"

/* 函数内分支回填 */
export class La64BranchFixup {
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

/* 落盘用重定位种类 */
export enum La64RelocKind: int {
    LrkCall = 0,
    LrkAddress = 1,
    LrkData32 = 2,
    LrkData64 = 3
}

export class La64Relocation {
    var offset: int = 0
    var kind: int = La64RelocKind.LrkCall
    var symbol: string = ""

    init(offset: int, kind: int, symbol: string) {
        this.offset = offset
        this.kind = kind
        this.symbol = symbol
    }
}

export class La64CodeGenerator implements MirCodeGenerator {
    var context: SemanticContext
    var errors: int = 0
    var emitter: ByteEmitter
    var dataEmitter: ByteEmitter
    var encoder: La64Encoder
    var functionOffsets: Map<string, int>
    var stringCache: Map<string, string>
    var dataCounter: int = 0
    var currentFrame: int = 0
    var branchFixups: Vector<La64BranchFixup>
    var relocations: Vector<La64Relocation>
    var globalInitials: Map<string, int>

    init(context: SemanticContext) {
        this.context = context
        this.errors = 0
        this.emitter = new ByteEmitter()
        this.dataEmitter = new ByteEmitter()
        this.encoder = new La64Encoder(this.emitter)
        this.functionOffsets = new Map<string, int>()
        this.stringCache = new Map<string, string>()
        this.dataCounter = 0
        this.currentFrame = 0
        this.branchFixups = []
        this.relocations = []
        this.globalInitials = new Map<string, int>()
    }

    declareGlobal(symbol_name: string, initial: int) {
        if !this.globalInitials.has(symbol_name) {
            this.globalInitials.set(symbol_name, initial)
        }
    }

    errorCount(): int {
        return this.errors
    }

    backendError(message: string) {
        this.errors += 1
        this.context.bag.error(this.context.currentSource, 0, 0, "B0036", message)
    }

    /* ---------------------------------------------------------------- 栈槽 */

    slotOffset(register: int): int {
        return -8 * (register + 1)
    }

    loadReg(target_register: int, register: int) {
        var offset = this.slotOffset(register)
        if offset >= -2048 {
            this.encoder.loadDouble(target_register, La64Reg.Fp, offset)
            return
        }
        this.encoder.loadConst(La64Reg.T8, offset)
        this.encoder.addRegs(La64Reg.T8, La64Reg.Fp, La64Reg.T8)
        this.encoder.loadDouble(target_register, La64Reg.T8, 0)
    }

    storeReg(register: int, source_register: int) {
        var offset = this.slotOffset(register)
        if offset >= -2048 {
            this.encoder.storeDouble(source_register, La64Reg.Fp, offset)
            return
        }
        this.encoder.loadConst(La64Reg.T8, offset)
        this.encoder.addRegs(La64Reg.T8, La64Reg.Fp, La64Reg.T8)
        this.encoder.storeDouble(source_register, La64Reg.T8, 0)
    }

    /* ---------------------------------------------------------------- 序言/尾声 */

    adjustStack(amount: int) {
        if amount >= -2048 && amount <= 2047 {
            this.encoder.addImmediate(La64Reg.Sp, La64Reg.Sp, amount)
            return
        }
        this.encoder.loadConst(La64Reg.T8, amount)
        this.encoder.addRegs(La64Reg.Sp, La64Reg.Sp, La64Reg.T8)
    }

    emitPrologue(frame: int) {
        this.adjustStack(0 - frame)
        this.storeAtSpOffset(La64Reg.Ra, frame - 8)
        this.storeAtSpOffset(La64Reg.Fp, frame - 16)
        this.addFromSp(La64Reg.Fp, frame - 16)
    }

    emitEpilogue() {
        var frame = this.currentFrame
        this.loadAtSpOffset(La64Reg.Ra, frame - 8)
        this.loadAtSpOffset(La64Reg.Fp, frame - 16)
        this.adjustStack(frame)
        this.encoder.returnToRa()
    }

    /* sp + 偏移超出 12 位立即数范围时，借 t8 算地址 */
    storeAtSpOffset(register: int, offset: int) {
        if offset >= -2048 && offset <= 2047 {
            this.encoder.storeDouble(register, La64Reg.Sp, offset)
            return
        }
        this.encoder.loadConst(La64Reg.T8, offset)
        this.encoder.addRegs(La64Reg.T8, La64Reg.Sp, La64Reg.T8)
        this.encoder.storeDouble(register, La64Reg.T8, 0)
    }

    loadAtSpOffset(register: int, offset: int) {
        if offset >= -2048 && offset <= 2047 {
            this.encoder.loadDouble(register, La64Reg.Sp, offset)
            return
        }
        this.encoder.loadConst(La64Reg.T8, offset)
        this.encoder.addRegs(La64Reg.T8, La64Reg.Sp, La64Reg.T8)
        this.encoder.loadDouble(register, La64Reg.T8, 0)
    }

    addFromSp(register: int, offset: int) {
        if offset >= -2048 && offset <= 2047 {
            this.encoder.addImmediate(register, La64Reg.Sp, offset)
            return
        }
        this.encoder.loadConst(La64Reg.T8, offset)
        this.encoder.addRegs(register, La64Reg.Sp, La64Reg.T8)
    }

    /* ---------------------------------------------------------------- 发射辅助 */

    /* 条件分支：16 位字偏移，函数体结束后回填 */
    emitBranchEqual(rj: int, rd: int, label: string) {
        var position = this.emitter.position()
        var base_word = this.encoder.encode16(La64OpBr.Beq, rj, rd, 0)
        this.encoder.word(base_word)
        this.branchFixups.push(new La64BranchFixup(position, base_word, 0, label))
    }

    emitBranchNotEqual(rj: int, rd: int, label: string) {
        var position = this.emitter.position()
        var base_word = this.encoder.encode16(La64OpBr.Bne, rj, rd, 0)
        this.encoder.word(base_word)
        this.branchFixups.push(new La64BranchFixup(position, base_word, 0, label))
    }

    /* 无条件跳转：26 位字偏移 */
    emitJump(label: string) {
        var position = this.emitter.position()
        var base_word = this.encoder.encode26(La64OpBr.B, 0)
        this.encoder.word(base_word)
        this.branchFixups.push(new La64BranchFixup(position, base_word, 1, label))
    }

    /* bl 符号：R_LARCH_B26，由链接器/写盘阶段解析 */
    emitCall(symbol: string) {
        var position = this.emitter.position()
        this.encoder.branchLinkRelative(0)
        this.relocations.push(new La64Relocation(position, La64RelocKind.LrkCall, symbol))
    }

    /* 取符号地址：pcalau12i + addi.d（%pc_hi20 / %pc_lo12） */
    emitAddressOf(label: string, target_register: int) {
        var position = this.emitter.position()
        this.encoder.word(this.encoder.encode20(La64Op20.Pcalau12i, target_register, 0))
        this.encoder.addImmediate(target_register, target_register, 0)
        this.relocations.push(new La64Relocation(position, La64RelocKind.LrkAddress, label))
    }

    /* ---------------------------------------------------------------- 函数 */

    generateFunction(function_node: MirFunction) {
        if function_node.isExtern {
            return
        }
        if this.functionOffsets.has(function_node.symbolName) {
            return
        }
        this.functionOffsets.set(function_node.symbolName, this.emitter.position())
        var frame = align_up(16 + function_node.registerCount * 8, 16)
        this.currentFrame = frame
        this.emitPrologue(frame)
        var parameter_index = 0
        while parameter_index < function_node.parameters.length {
            if parameter_index < this.encoder.argumentRegisterCount() {
                this.storeReg(function_node.parameters[parameter_index],
                              this.encoder.argumentRegister(parameter_index))
            } else {
                this.backendError("loongarch 后端暂不支持超过 8 个形参：" +
                                  function_node.symbolName)
            }
            parameter_index += 1
        }
        for instr in function_node.instructions {
            this.emitInstruction(function_node, instr)
        }
        this.encoder.addImmediate(La64Reg.A0, La64Reg.Zero, 0)
        this.emitEpilogue()
        this.resolveBranchFixups()
    }

    labelName(function_node: MirFunction, label: string): string {
        return function_node.symbolName + "$" + label
    }

    resolveBranchFixups() {
        for fixup in this.branchFixups {
            var target = this.emitter.labelOffset(fixup.label)
            if target < 0 {
                this.backendError("loongarch 后端找不到跳转标签：" + fixup.label)
                continue
            }
            var word_offset = (target - fixup.position) / 4
            var word = fixup.baseWord
            if fixup.kind == 0 {
                /* 16 位条件分支：保留 opcode[31:26]、rj[9:5]、imm5[4:0]，重写 offs16[25:10] */
                word = (fixup.baseWord & 0xFC0003FF) | ((word_offset & 0xFFFF) << 10)
            } else {
                var value = word_offset & 0x3FFFFFF
                word = (fixup.baseWord & 0xFC000000) | (value & 0xFFFF) |
                       (((value >> 16) & 0x3FF) << 16)
            }
            this.emitter.patchInt32(fixup.position, word)
        }
    }

    /* ---------------------------------------------------------------- 指令 */

    emitInstruction(function_node: MirFunction, instr: MirInstr) {
        var opcode = instr.opcode
        if opcode == MirOpcode.MoNop {
            return
        }
        if opcode == MirOpcode.MoLabel {
            this.emitter.bindLabel(this.labelName(function_node, instr.target))
            return
        }
        if opcode == MirOpcode.MoJump {
            this.emitJump(this.labelName(function_node, instr.target))
            return
        }
        if opcode == MirOpcode.MoJumpIfZero {
            this.loadReg(La64Reg.T0, instr.src1)
            this.branchSkip(function_node, true, instr.target)
            return
        }
        if opcode == MirOpcode.MoJumpIfNotZero {
            this.loadReg(La64Reg.T0, instr.src1)
            this.branchSkip(function_node, false, instr.target)
            return
        }
        if opcode == MirOpcode.MoConstInt {
            this.encoder.loadConst(La64Reg.T0, instr.intValue)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoConstFloat {
            var bits = strconv.f64_bits(instr.floatValue)
            this.encoder.loadConst(La64Reg.T0, bits)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoConstString {
            var label = this.internString(instr.textValue)
            this.emitAddressOf(label, La64Reg.T0)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoMove {
            this.loadReg(La64Reg.T0, instr.src1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoAdd {
            this.emitBinaryRegs(instr)
            this.encoder.addRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoSub {
            this.emitBinaryRegs(instr)
            this.encoder.subRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoMul {
            this.emitBinaryRegs(instr)
            this.encoder.mulRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoDiv {
            this.emitBinaryRegs(instr)
            this.encoder.divRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoMod {
            this.emitBinaryRegs(instr)
            this.encoder.modRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoBitAnd {
            this.emitBinaryRegs(instr)
            this.encoder.andRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoBitOr {
            this.emitBinaryRegs(instr)
            this.encoder.orRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoBitXor {
            this.emitBinaryRegs(instr)
            this.encoder.xorRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoShl {
            this.emitShiftRegs(instr)
            this.encoder.shiftLeftRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoShr {
            this.emitShiftRegs(instr)
            this.encoder.shiftArithRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoNeg {
            this.loadReg(La64Reg.T0, instr.src1)
            this.encoder.subRegs(La64Reg.T0, La64Reg.Zero, La64Reg.T0)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoBitNot {
            this.loadReg(La64Reg.T0, instr.src1)
            this.encoder.norRegs(La64Reg.T0, La64Reg.T0, La64Reg.Zero)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoLogicalNot {
            this.loadReg(La64Reg.T0, instr.src1)
            this.encoder.sltiuImmediate(La64Reg.T0, La64Reg.T0, 1)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoCompare {
            this.emitCompare(instr)
            return
        }
        if opcode == MirOpcode.MoCall || opcode == MirOpcode.MoCallMethod {
            this.emitCallInstruction(instr)
            return
        }
        if opcode == MirOpcode.MoNewObject {
            this.encoder.addImmediate(La64Reg.A0, La64Reg.Zero, 1)
            this.encoder.loadConst(La64Reg.A1, instr.intValue)
            this.emitCall("calloc")
            this.storeReg(instr.dest, La64Reg.A0)
            return
        }
        if opcode == MirOpcode.MoLoadField {
            this.loadReg(La64Reg.T0, instr.src1)
            this.loadIndirect(La64Reg.T0, La64Reg.T0, instr.intValue)
            this.storeReg(instr.dest, La64Reg.T0)
            return
        }
        if opcode == MirOpcode.MoStoreField {
            this.loadReg(La64Reg.T0, instr.src1)
            this.loadReg(La64Reg.T1, instr.src2)
            this.storeIndirect(La64Reg.T0, La64Reg.T1, instr.intValue)
            return
        }
        if opcode == MirOpcode.MoReturn {
            if instr.src1 >= 0 {
                this.loadReg(La64Reg.A0, instr.src1)
            } else {
                this.encoder.addImmediate(La64Reg.A0, La64Reg.Zero, 0)
            }
            this.emitEpilogue()
            return
        }
        this.backendError("loongarch 后端尚未实现该 MIR 指令：opcode=" + (string)opcode)
    }

    /* 条件跳转：条件不成立时跳过紧跟的 b（用 16 位条件分支 + 26 位 b 组合） */
    branchSkip(function_node: MirFunction, jump_when_zero: bool, target: string) {
        this.dataCounter += 1
        var skip = this.labelName(function_node, "skip" + (string)this.dataCounter)
        if jump_when_zero {
            this.emitBranchNotEqual(La64Reg.T0, La64Reg.Zero, skip)
        } else {
            this.emitBranchEqual(La64Reg.T0, La64Reg.Zero, skip)
        }
        this.emitJump(this.labelName(function_node, target))
        this.emitter.bindLabel(skip)
    }

    emitBinaryRegs(instr: MirInstr) {
        this.loadReg(La64Reg.T0, instr.src1)
        this.loadReg(La64Reg.T1, instr.src2)
    }

    emitShiftRegs(instr: MirInstr) {
        this.loadReg(La64Reg.T0, instr.src1)
        if instr.src2 >= 0 {
            this.loadReg(La64Reg.T1, instr.src2)
        } else {
            this.encoder.loadConst(La64Reg.T1, instr.intValue)
        }
    }

    emitCompare(instr: MirInstr) {
        this.loadReg(La64Reg.T0, instr.src1)
        this.loadReg(La64Reg.T1, instr.src2)
        var compare_code = instr.intValue
        if compare_code == MirCompareOp.McEq {
            this.encoder.subRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.encoder.sltiuImmediate(La64Reg.T0, La64Reg.T0, 1)
        } else if compare_code == MirCompareOp.McNe {
            this.encoder.subRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.encoder.sltuRegs(La64Reg.T0, La64Reg.Zero, La64Reg.T0)
        } else if compare_code == MirCompareOp.McLt {
            this.encoder.sltRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
        } else if compare_code == MirCompareOp.McLe {
            this.encoder.sltRegs(La64Reg.T0, La64Reg.T1, La64Reg.T0)
            this.encoder.xorImmediate(La64Reg.T0, La64Reg.T0, 1)
        } else if compare_code == MirCompareOp.McGt {
            this.encoder.sltRegs(La64Reg.T0, La64Reg.T1, La64Reg.T0)
        } else {
            this.encoder.sltRegs(La64Reg.T0, La64Reg.T0, La64Reg.T1)
            this.encoder.xorImmediate(La64Reg.T0, La64Reg.T0, 1)
        }
        this.storeReg(instr.dest, La64Reg.T0)
    }

    emitCallInstruction(instr: MirInstr) {
        if instr.symbol == "__builtin_print" || instr.symbol == "__builtin_println" {
            this.emitBuiltinPrint(instr)
            return
        }
        if instr.arguments.length > 8 {
            this.backendError("loongarch 调用实参超过 8 个暂不支持：" + instr.symbol)
            return
        }
        var index = 0
        while index < instr.arguments.length {
            this.loadReg(La64Reg.A0 + index, instr.arguments[index])
            index += 1
        }
        this.emitCall(instr.symbol)
        if instr.dest >= 0 {
            this.storeReg(instr.dest, La64Reg.A0)
        }
    }

    emitBuiltinPrint(instr: MirInstr) {
        var index = 0
        while index < instr.arguments.length {
            if index > 0 {
                this.encoder.addImmediate(La64Reg.A0, La64Reg.Zero, 32)
                this.emitCall("putchar")
            }
            this.loadReg(La64Reg.A0, instr.arguments[index])
            this.emitCall("puts")
            index += 1
        }
        if instr.symbol == "__builtin_println" {
            this.encoder.addImmediate(La64Reg.A0, La64Reg.Zero, 10)
            this.emitCall("putchar")
        }
        if instr.dest >= 0 {
            this.encoder.addImmediate(La64Reg.A0, La64Reg.Zero, 0)
            this.storeReg(instr.dest, La64Reg.A0)
        }
    }

    loadIndirect(target_register: int, base_register: int, offset: int) {
        if offset >= -2048 && offset <= 2047 {
            this.encoder.loadDouble(target_register, base_register, offset)
            return
        }
        this.encoder.loadConst(La64Reg.T8, offset)
        this.encoder.addRegs(La64Reg.T8, base_register, La64Reg.T8)
        this.encoder.loadDouble(target_register, La64Reg.T8, 0)
    }

    storeIndirect(base_register: int, source_register: int, offset: int) {
        if offset >= -2048 && offset <= 2047 {
            this.encoder.storeDouble(source_register, base_register, offset)
            return
        }
        this.encoder.loadConst(La64Reg.T8, offset)
        this.encoder.addRegs(La64Reg.T8, base_register, La64Reg.T8)
        this.encoder.storeDouble(source_register, La64Reg.T8, 0)
    }

    /* ---------------------------------------------------------------- 数据 */

    internString(text_value: string): string {
        if this.stringCache.has(text_value) {
            return this.stringCache[text_value]
        }
        this.dataCounter += 1
        var label = ".Lstr_" + (string)this.dataCounter
        this.dataEmitter.bindLabel(label)
        var index = 0
        while index < text_value.length {
            this.dataEmitter.emitByte(text_value.charCodeAt(index) & 255)
            index += 1
        }
        this.dataEmitter.emitByte(0)
        this.stringCache.set(text_value, label)
        return label
    }

    /* ---------------------------------------------------------------- 落盘 */

    writeObject(path: string): bool {
        var writer = new La64ElfWriter(this)
        return writer.writeObject(path)
    }

    writeExecutable(path: string): bool {
        var writer = new La64ExecWriter(this)
        return writer.write(path)
    }

    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int {
        return 0
    }

    resolveLocalLabels() {
        this.resolveBranchFixups()
    }

    /* .rel.text 条目数：取地址的一对指令占两条 */
    relocationEntryCount(): int {
        var count = 0
        for relocation in this.relocations {
            if relocation.kind == La64RelocKind.LrkAddress {
                count += 2
            } else {
                count += 1
            }
        }
        return count
    }

    localLabels(): Vector<string> {
        var names: Vector<string> = []
        for label_name in this.dataEmitter.labels.keys() {
            names.push(label_name)
        }
        return names
    }

    externalSymbols(): Vector<string> {
        var names: Vector<string> = []
        for relocation in this.relocations {
            var known = false
            for existing in names {
                if existing == relocation.symbol {
                    known = true
                }
            }
            if !known && !this.functionOffsets.has(relocation.symbol) &&
               this.dataEmitter.labelOffset(relocation.symbol) < 0 {
                names.push(relocation.symbol)
            }
        }
        return names
    }
}

/* ---------------------------------------------------------------- ELF64 目标文件 */

export class La64ElfWriter {
    var code: La64CodeGenerator

    init(code: La64CodeGenerator) {
        this.code = code
    }

    writeObject(path: string): bool {
        var local_names = this.code.localLabels()
        var global_names: Vector<string> = []
        for function_name in this.code.functionOffsets.keys() {
            global_names.push(function_name)
        }
        var external_names = this.code.externalSymbols()
        var symbol_count = 1 + local_names.length + global_names.length + external_names.length
        var local_end = 1 + local_names.length

        var strtab = new PeBuffer()
        strtab.writeU8(0)
        var name_offsets: Vector<int> = []
        name_offsets.push(0)
        for local_name in local_names {
            name_offsets.push(strtab.size())
            strtab.writeAsciiZ(local_name)
        }
        for global_name in global_names {
            name_offsets.push(strtab.size())
            strtab.writeAsciiZ(global_name)
        }
        for external_name in external_names {
            name_offsets.push(strtab.size())
            strtab.writeAsciiZ(external_name)
        }

        var section_names: Vector<string> = [".text", ".rel.text", ".rodata",
                                           ".symtab", ".strtab", ".shstrtab"]
        var shstrtab = new PeBuffer()
        shstrtab.writeU8(0)
        var section_name_offsets: Vector<int> = []
        for section_name in section_names {
            section_name_offsets.push(shstrtab.size())
            shstrtab.writeAsciiZ(section_name)
        }

        var text_size = this.code.emitter.length()
        var rela_size = this.code.relocationEntryCount() * 16
        var rodata_size = this.code.dataEmitter.length()
        var symtab_size = symbol_count * 24
        var text_offset = 64
        var rel_offset = align_up(text_offset + text_size, 8)
        var rodata_offset = align_up(rel_offset + rela_size, 8)
        var symtab_offset = align_up(rodata_offset + rodata_size, 8)
        var strtab_offset = symtab_offset + symtab_size
        var shstrtab_offset = strtab_offset + strtab.size()
        var section_header_offset = align_up(shstrtab_offset + shstrtab.size(), 8)

        var out = new PeBuffer()
        out.writeU8(0x7F)
        out.writeAscii("ELF")
        out.writeU8(2)                  /* EI_CLASS：64 位 */
        out.writeU8(1)                  /* EI_DATA：小端 */
        out.writeU8(1)
        out.writeU8(0)
        out.writeU8(0)
        out.writeZeros(7)
        out.writeU16(1)                 /* ET_REL */
        out.writeU16(258)               /* EM_LOONGARCH */
        out.writeU32(1)
        out.writeU64(0)
        out.writeU64(0)
        out.writeU64(section_header_offset)
        out.writeU32(0x00000041)        /* e_flags：LP64 + OBJABI_V1 */
        out.writeU16(64)
        out.writeU16(0)
        out.writeU16(0)
        out.writeU16(64)
        out.writeU16(7)
        out.writeU16(6)                 /* e_shstrndx：.shstrtab */

        out.fillTo(text_offset)
        out.writeBytesSequence(this.code.emitter.bytes())
        out.fillTo(rel_offset)
        for relocation in this.code.relocations {
            var symbol_index = la64_symbol_index(relocation.symbol, local_names, global_names,
                                                 external_names)
            if relocation.kind == La64RelocKind.LrkCall {
                out.writeU64(relocation.offset)
                out.writeU64((symbol_index << 32) | La64Reloc.Reloc26)
                continue
            }
            if relocation.kind == La64RelocKind.LrkAddress {
                out.writeU64(relocation.offset)
                out.writeU64((symbol_index << 32) | La64Reloc.RelocPcalaHi20)
                out.writeU64(relocation.offset + 4)
                out.writeU64((symbol_index << 32) | La64Reloc.RelocPcalaLo12)
                continue
            }
            if relocation.kind == La64RelocKind.LrkData64 {
                out.writeU64(relocation.offset)
                out.writeU64((symbol_index << 32) | La64Reloc.Reloc64)
                continue
            }
            out.writeU64(relocation.offset)
            out.writeU64((symbol_index << 32) | La64Reloc.Reloc32)
            continue
        }
        out.fillTo(rodata_offset)
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        out.fillTo(symtab_offset)
        la64_write_symbol(out, 0, 0, 0, 0, 0)
        var local_index = 0
        while local_index < local_names.length {
            var label_value = this.code.dataEmitter.labelOffset(local_names[local_index])
            la64_write_symbol(out, name_offsets[local_index + 1], label_value, 1, 3, 0)
            local_index += 1
        }
        var global_index = 0
        while global_index < global_names.length {
            la64_write_symbol(out, name_offsets[local_end + global_index],
                              this.code.functionOffsets[global_names[global_index]], 2, 1, 1)
            global_index += 1
        }
        var external_index = 0
        while external_index < external_names.length {
            la64_write_symbol(out, name_offsets[local_end + global_names.length + external_index],
                              0, 2, 0, 1)
            external_index += 1
        }
        out.fillTo(strtab_offset)
        out.writeBytesSequence(strtab.data.bytes())
        out.fillTo(shstrtab_offset)
        out.writeBytesSequence(shstrtab.data.bytes())
        out.fillTo(section_header_offset)
        la64_write_section(out, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        la64_write_section(out, section_name_offsets[0], 1, 0x6, text_offset, text_size,
                           0, 0, 4, 0)
        la64_write_section(out, section_name_offsets[1], 9, 0, rel_offset, rela_size,
                           4, 1, 8, 16)
        la64_write_section(out, section_name_offsets[2], 1, 0x2, rodata_offset, rodata_size,
                           0, 0, 8, 0)
        la64_write_section(out, section_name_offsets[3], 2, 0, symtab_offset, symtab_size,
                           5, local_end, 8, 24)
        la64_write_section(out, section_name_offsets[4], 3, 0, strtab_offset, strtab.size(),
                           0, 0, 1, 0)
        la64_write_section(out, section_name_offsets[5], 3, 0, shstrtab_offset,
                           shstrtab.size(), 0, 0, 1, 0)
        fs.write_bytes(path, out.data)
        return true
    }
}

export function la64_symbol_index(symbol: string, local_names: Vector<string>,
                           global_names: Vector<string>,
                           external_names: Vector<string>): int {
    var index = 0
    while index < local_names.length {
        if local_names[index] == symbol {
            return 1 + index
        }
        index += 1
    }
    index = 0
    while index < global_names.length {
        if global_names[index] == symbol {
            return 1 + local_names.length + index
        }
        index += 1
    }
    index = 0
    while index < external_names.length {
        if external_names[index] == symbol {
            return 1 + local_names.length + global_names.length + index
        }
        index += 1
    }
    return 0
}

export function la64_write_symbol(out: PeBuffer, name_offset: int, value: int, symbol_type: int,
                           section_index: int, bind: int) {
    out.writeU32(name_offset)
    out.writeU8(((bind & 15) << 4) | (symbol_type & 15))
    out.writeU8(0)
    out.writeU16(section_index)
    out.writeU64(value)
    out.writeU64(0)
}

export function la64_write_section(out: PeBuffer, name_offset: int, section_type: int, flags: int,
                            offset: int, size: int, link: int, info: int,
                            alignment: int, entry_size: int) {
    out.writeU32(name_offset)
    out.writeU32(section_type)
    out.writeU64(flags)
    out.writeU64(0)
    out.writeU64(offset)
    out.writeU64(size)
    out.writeU32(link)
    out.writeU32(info)
    out.writeU64(alignment)
    out.writeU64(entry_size)
}

/* ---------------------------------------------------------------- 可执行文件 */

export function la64_main_symbol(code: La64CodeGenerator): string {
    if code.functionOffsets.has("_YI_F_main") {
        return "_YI_F_main"
    }
    for function_name in code.functionOffsets.keys() {
        if function_name.endsWith("main") {
            return function_name
        }
    }
    return ""
}

/* 把 .text 内的重定位算成绝对地址写死 */
export function la64_apply_relocations(code: La64CodeGenerator, text_offset: int,
                                rodata_offset: int, image_base: int): bool {
    for relocation in code.relocations {
        var target = -1
        if code.functionOffsets.has(relocation.symbol) {
            target = image_base + text_offset + code.functionOffsets[relocation.symbol]
        } else {
            var label_offset = code.dataEmitter.labelOffset(relocation.symbol)
            if label_offset >= 0 {
                target = image_base + rodata_offset + label_offset
            }
        }
        if target < 0 {
            code.backendError("loongarch 可执行文件不支持外部符号 '" + relocation.symbol +
                              "'（请用 --emit=obj 生成目标文件后与运行时链接）")
            return false
        }
        if relocation.kind == La64RelocKind.LrkCall {
            /* bl：26 位字偏移 */
            var position = image_base + text_offset + relocation.offset
            var word_offset = (target - position) / 4
            var call_word = code.emitter.buffer.getUint32(relocation.offset)
            var value = word_offset & 0x3FFFFFF
            code.emitter.patchInt32(relocation.offset,
                                    (call_word & 0xFC000000) | (value & 0xFFFF) |
                                    (((value >> 16) & 0x3FF) << 16))
            continue
        }
        if relocation.kind == La64RelocKind.LrkData64 {
            code.emitter.patchInt32(relocation.offset, target & 0xFFFFFFFF)
            code.emitter.patchInt32(relocation.offset + 4, (target >> 32) & 0xFFFFFFFF)
            continue
        }
        if relocation.kind == La64RelocKind.LrkData32 {
            code.emitter.patchInt32(relocation.offset, target & 0xFFFFFFFF)
            continue
        }
        /* 地址对：pcalau12i（页相对高 20 位） + addi.d（低 12 位） */
        var instruction_address = image_base + text_offset + relocation.offset
        var page_base = instruction_address & 0xFFFFF000
        var relative = target - page_base
        var high20 = (relative + 0x800) >> 12
        var low12 = relative - (high20 << 12)
        var upper_word = code.emitter.buffer.getUint32(relocation.offset)
        code.emitter.patchInt32(relocation.offset,
                                (upper_word & 0xFE00001F) |
                                ((high20 & 0xFFFFF) << 5))
        var lower_word = code.emitter.buffer.getUint32(relocation.offset + 4)
        code.emitter.patchInt32(relocation.offset + 4,
                                (lower_word & 0xFFC003FF) | ((low12 & 0xFFF) << 10))
    }
    return true
}

/* LoongArch64 静态可执行文件（ELF64，单 PT_LOAD） */
export class La64ExecWriter {
    var code: La64CodeGenerator
    var imageBase: int = 0x10000

    init(code: La64CodeGenerator) {
        this.code = code
    }

    write(path: string): bool {
        var global_names: Vector<string> = []
        for global_name in this.code.globalInitials.keys() {
            global_names.push(global_name)
        }
        var data_size = global_names.length * 8
        var start_offset = align_up(64 + 56, 16)
        var start_size = 20
        var text_offset = start_offset + start_size
        var text_size = this.code.emitter.length()
        var rodata_offset = text_offset + text_size
        var rodata_size = this.code.dataEmitter.length()
        var data_offset = rodata_offset + rodata_size
        var file_size = data_offset + data_size
        var memory_size = align_up(file_size, 0x1000)

        var main_name = la64_main_symbol(this.code)
        if main_name.length == 0 {
            this.code.backendError("loongarch 可执行文件找不到入口函数 main")
            return false
        }
        if !la64_apply_relocations(this.code, text_offset, rodata_offset, this.imageBase) {
            return false
        }
        var main_address = this.imageBase + text_offset +
                           this.code.functionOffsets[main_name]
        /* 桩：bl main / ori a7, zero, 94 / syscall 0 / nop */
        var stub_position = this.imageBase + start_offset
        var stub_offset_words = (main_address - stub_position) / 4
        var stub_value = stub_offset_words & 0x3FFFFFF

        var out = new PeBuffer()
        out.writeU8(0x7F)
        out.writeAscii("ELF")
        out.writeU8(2)                  /* 64 位 */
        out.writeU8(1)
        out.writeU8(1)
        out.writeU8(0)
        out.writeU8(0)
        out.writeZeros(7)
        out.writeU16(2)                 /* ET_EXEC */
        out.writeU16(258)               /* EM_LOONGARCH */
        out.writeU32(1)
        out.writeU64(this.imageBase + start_offset)
        out.writeU64(64)                /* e_phoff */
        out.writeU64(0)
        out.writeU32(0x00000041)        /* LP64 + OBJABI_V1 */
        out.writeU16(64)
        out.writeU16(56)
        out.writeU16(1)
        out.writeU16(0)
        out.writeU16(0)
        out.writeU16(0)
        out.writeU32(1)                 /* PT_LOAD */
        out.writeU32(7)                 /* R|W|X */
        out.writeU64(0)
        out.writeU64(this.imageBase)
        out.writeU64(this.imageBase)
        out.writeU64(file_size)
        out.writeU64(memory_size)
        out.writeU64(0x1000)

        out.fillTo(start_offset)
        /* bl main（26 位字偏移，低 16 位在前）+ 退出号 + syscall + 填充 */
        out.writeU32((La64OpBr.Bl << 26) | (stub_value & 0xFFFF) |
                     (((stub_value >> 16) & 0x3FF) << 16))
        out.writeU32(this.code.encoder.encode12(La64Op12.Ori, La64Reg.A7, La64Reg.Zero, 94))
        out.writeU32(this.code.encoder.encode15(0x56, 0))
        out.writeU32(0x03400000)
        out.fillTo(text_offset)
        out.writeBytesSequence(this.code.emitter.bytes())
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        var data_index = 0
        while data_index < global_names.length {
            out.writeU64(this.code.globalInitials[global_names[data_index]])
            data_index += 1
        }
        fs.write_bytes(path, out.data)
        return true
    }
}
