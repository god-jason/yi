// ============================================================================
// compiler / backend —— mips（mips32 r2 o32 / mips64 r2 n64，小端）代码生成器
//
// 与 riscv 后端同构：每个虚拟寄存器一个栈槽，运算走 t0/t1 中转，指令直接编码。
//
// 栈帧（frame = 2 个槽存 ra/s0 + 局部槽，向上对齐到 8 或 16）：
//      addiu sp, sp, -frame
//      sw    ra, frame-4(sp)        （mips64：sd ra, frame-8(sp)）
//      sw    s0, frame-8(sp)        （mips64：sd s0, frame-16(sp)）
//      addiu s0, sp, frame-8        （mips64：addiu s0, sp, frame-16）
//   槽位相对 s0 向下排：槽 n 在 s0 - 槽宽*(n+1)；
//   尾声：ld/sw 还原 ra、s0 → addiu sp, sp, frame → jr ra → nop（延迟槽）。
//
// 分支延迟槽：所有分支/跳转后面固定跟一条 nop，指令选择不做延迟槽调度。
//
// 重定位（自己定义三种，落盘时映射成 R_MIPS_*）：
//   * 调用：jal 占位 + R_MIPS_26；
//   * 取符号地址：lui + addiu 一对 + R_MIPS_HI16 / R_MIPS_LO16；
//   * 数据指针（本版本只有可执行文件的 .data 用得上）：R_MIPS_32 / R_MIPS_64。
//
// 输出两种形态：ET_REL 目标文件（ELF32/ELF64 随字长）与 ET_EXEC 静态可执行文件
// （单 PT_LOAD，基址 0x10000，重定位在写盘前算成立即数写死）。
// ============================================================================

import "backend" { ByteEmitter, MirCodeGenerator }
import "linker" { PeBuffer }
import "mir" { MirCompareOp, MirFunction, MirInstr, MirOpcode }
import "semantic" { SemanticContext, align_up }

import "fs"
import "strconv"

/* 分支回填（函数内标签） */
export class MipsBranchFixup {
    var position: int = 0
    var baseWord: int = 0
    /* 0 = beq/bne 一类（I 型），1 = 无条件跳转（beq zero,zero） */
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
export enum MipsRelocKind: int {
    /* jal 的 26 位字索引 */
    MrkCall = 0,
    /* lui + addiu 一对，取符号地址 */
    MrkAddress = 1,
    /* 32 位数据指针 */
    MrkData32 = 2,
    /* 64 位数据指针 */
    MrkData64 = 3
}

export class MipsRelocation {
    var offset: int = 0
    var kind: int = MipsRelocKind.MrkCall
    var symbol: string = ""

    init(offset: int, kind: int, symbol: string) {
        this.offset = offset
        this.kind = kind
        this.symbol = symbol
    }
}

export class MipsCodeGenerator implements MirCodeGenerator {
    var context: SemanticContext
    var errors: int = 0
    var emitter: ByteEmitter
    var dataEmitter: ByteEmitter
    var encoder: MipsEncoder
    /* true = mips64（n64），false = mips32（o32） */
    var is64: bool
    var cpu: string
    var functionOffsets: Map<string, int>
    var stringCache: Map<string, string>
    var dataCounter: int = 0
    var currentFrame: int = 0
    var branchFixups: Vector<MipsBranchFixup>
    var relocations: Vector<MipsRelocation>
    /* 全局变量初值表（可执行文件的 .data 段用） */
    var globalInitials: Map<string, int>

    init(context: SemanticContext, cpu: string) {
        this.context = context
        this.errors = 0
        this.emitter = new ByteEmitter()
        this.dataEmitter = new ByteEmitter()
        this.is64 = cpu == "mips64"
        this.cpu = cpu
        this.encoder = new MipsEncoder(this.emitter, this.is64)
        this.functionOffsets = new Map<string, int>()
        this.stringCache = new Map<string, string>()
        this.dataCounter = 0
        this.currentFrame = 0
        this.branchFixups = []
        this.relocations = []
        this.globalInitials = new Map<string, int>()
    }

    /* 槽宽：mips32 4 字节，mips64 8 字节 */
    slotSize(): int {
        if this.is64 {
            return 8
        }
        return 4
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
        this.context.bag.error(this.context.currentSource, 0, 0, "B0035", message)
    }

    /* ---------------------------------------------------------------- 栈槽 */

    slotOffset(register: int): int {
        return 0 - this.slotSize() * (register + 1)
    }

    loadReg(target_register: int, register: int) {
        var offset = this.slotOffset(register)
        if offset >= -32768 {
            this.encoder.loadWord(target_register, MipsReg.S0, offset)
            return
        }
        this.encoder.loadImm(MipsReg.T2, offset)
        this.encoder.addRegs(MipsReg.T2, MipsReg.S0, MipsReg.T2)
        this.encoder.loadWord(target_register, MipsReg.T2, 0)
    }

    storeReg(register: int, source_register: int) {
        var offset = this.slotOffset(register)
        if offset >= -32768 {
            this.encoder.storeWord(source_register, MipsReg.S0, offset)
            return
        }
        this.encoder.loadImm(MipsReg.T2, offset)
        this.encoder.addRegs(MipsReg.T2, MipsReg.S0, MipsReg.T2)
        this.encoder.storeWord(source_register, MipsReg.T2, 0)
    }

    /* ---------------------------------------------------------------- 序言/尾声 */

    adjustStack(amount: int) {
        if amount >= -32768 && amount <= 32767 {
            this.encoder.addImmediate(MipsReg.Sp, MipsReg.Sp, amount)
            return
        }
        this.encoder.loadImm(MipsReg.T2, amount)
        this.encoder.addRegs(MipsReg.Sp, MipsReg.Sp, MipsReg.T2)
    }

    emitPrologue(frame: int) {
        var slot = this.slotSize()
        this.adjustStack(0 - frame)
        this.encoder.storeWord(MipsReg.Ra, MipsReg.Sp, frame - slot)
        this.encoder.storeWord(MipsReg.S0, MipsReg.Sp, frame - 2 * slot)
        this.encoder.addImmediate(MipsReg.S0, MipsReg.Sp, frame - 2 * slot)
    }

    emitEpilogue() {
        var slot = this.slotSize()
        var frame = this.currentFrame
        this.encoder.loadWord(MipsReg.Ra, MipsReg.Sp, frame - slot)
        this.encoder.loadWord(MipsReg.S0, MipsReg.Sp, frame - 2 * slot)
        this.adjustStack(frame)
        this.encoder.jumpRegister(MipsReg.Ra)
        this.encoder.nop()
    }

    /* ---------------------------------------------------------------- 发射辅助 */

    /* 条件分支：先发偏移 0 的基字，函数体结束后回填；延迟槽补 nop */
    emitBranchEqual(rs: int, rt: int, label: string) {
        var position = this.emitter.position()
        var base_word = this.encoder.itype(0x04, rs, rt, 0)
        this.encoder.word(base_word)
        this.encoder.nop()
        this.branchFixups.push(new MipsBranchFixup(position, base_word, 0, label))
    }

    emitBranchNotEqual(rs: int, rt: int, label: string) {
        var position = this.emitter.position()
        var base_word = this.encoder.itype(0x05, rs, rt, 0)
        this.encoder.word(base_word)
        this.encoder.nop()
        this.branchFixups.push(new MipsBranchFixup(position, base_word, 0, label))
    }

    /* 无条件跳转：beq zero, zero, label（相对偏移，±128KB） */
    emitJump(label: string) {
        var position = this.emitter.position()
        var base_word = this.encoder.itype(0x04, MipsReg.Zero, MipsReg.Zero, 0)
        this.encoder.word(base_word)
        this.encoder.nop()
        this.branchFixups.push(new MipsBranchFixup(position, base_word, 1, label))
    }

    /* jal 符号：26 位字索引走 R_MIPS_26，延迟槽补 nop */
    emitCall(symbol: string) {
        var position = this.emitter.position()
        this.encoder.jumpAndLinkIndex(0)
        this.encoder.nop()
        this.relocations.push(new MipsRelocation(position, MipsRelocKind.MrkCall, symbol))
    }

    /* 取符号地址：lui reg,%hi(sym) / addiu reg,reg,%lo(sym) */
    emitAddressOf(label: string, target_register: int) {
        var position = this.emitter.position()
        this.encoder.loadUpper(target_register, 0)
        this.encoder.addImmediate(target_register, target_register, 0)
        this.relocations.push(new MipsRelocation(position, MipsRelocKind.MrkAddress, label))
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
        var slot = this.slotSize()
        var frame = align_up(2 * slot + function_node.registerCount * slot, 2 * slot)
        this.currentFrame = frame
        if frame > 32767 {
            this.backendError("mips 后端函数帧过大（" + (string)frame + " 字节）：" +
                              function_node.symbolName)
            frame = 32767
            this.currentFrame = frame
        }
        this.emitPrologue(frame)
        /* 形参：o32 用 a0-a3，n64 用 a0-a7 */
        var argument_count = this.encoder.argumentRegisterCount()
        var parameter_index = 0
        while parameter_index < function_node.parameters.length {
            if parameter_index < argument_count {
                this.storeReg(function_node.parameters[parameter_index],
                              this.encoder.argumentRegister(parameter_index))
            } else {
                this.backendError("mips 后端暂不支持超过 " + (string)argument_count +
                                  " 个形参：" + function_node.symbolName)
            }
            parameter_index += 1
        }
        for instr in function_node.instructions {
            this.emitInstruction(function_node, instr)
        }
        /* 兜底返回 */
        this.encoder.addImmediate(MipsReg.V0, MipsReg.Zero, 0)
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
                this.backendError("mips 后端找不到跳转标签：" + fixup.label)
                continue
            }
            /* MIPS 分支偏移相对"分支指令 + 4"（延迟槽），单位是字 */
            var delta = (target - (fixup.position + 4)) / 4
            this.emitter.patchInt32(fixup.position, (fixup.baseWord & 0xFFFF0000) |
                                    (delta & 0xFFFF))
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
            this.loadReg(MipsReg.T0, instr.src1)
            this.branchSkipZero(function_node, MipsReg.T0, instr.target)
            return
        }
        if opcode == MirOpcode.MoJumpIfNotZero {
            this.loadReg(MipsReg.T0, instr.src1)
            this.branchSkipNonZero(function_node, MipsReg.T0, instr.target)
            return
        }
        if opcode == MirOpcode.MoConstInt {
            this.encoder.loadImm(MipsReg.T0, instr.intValue)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoConstFloat {
            var bits = strconv.f64_bits(instr.floatValue)
            this.encoder.loadImm(MipsReg.T0, bits)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoConstString {
            var label = this.internString(instr.textValue)
            this.emitAddressOf(label, MipsReg.T0)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoMove {
            this.loadReg(MipsReg.T0, instr.src1)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoAdd {
            this.emitBinaryRegs(instr)
            this.encoder.addRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoSub {
            this.emitBinaryRegs(instr)
            this.encoder.subRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoMul {
            this.emitBinaryRegs(instr)
            this.encoder.multiplyHiLo(MipsReg.T0, MipsReg.T1)
            this.encoder.moveFromLo(MipsReg.T0)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoDiv {
            this.emitBinaryRegs(instr)
            this.encoder.divideHiLo(MipsReg.T0, MipsReg.T1)
            this.encoder.moveFromLo(MipsReg.T0)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoMod {
            this.emitBinaryRegs(instr)
            this.encoder.divideHiLo(MipsReg.T0, MipsReg.T1)
            this.encoder.moveFromHi(MipsReg.T0)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoBitAnd {
            this.emitBinaryRegs(instr)
            this.encoder.andRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoBitOr {
            this.emitBinaryRegs(instr)
            this.encoder.orRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoBitXor {
            this.emitBinaryRegs(instr)
            this.encoder.xorRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoShl {
            this.emitShiftRegs(instr)
            this.encoder.shiftLeftRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoShr {
            this.emitShiftRegs(instr)
            this.encoder.shiftArithmeticRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoNeg {
            this.loadReg(MipsReg.T0, instr.src1)
            this.encoder.negReg(MipsReg.T0, MipsReg.T0)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoBitNot {
            this.loadReg(MipsReg.T0, instr.src1)
            this.encoder.notReg(MipsReg.T0, MipsReg.T0)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoLogicalNot {
            this.loadReg(MipsReg.T0, instr.src1)
            this.encoder.sltiuImmediate(MipsReg.T0, MipsReg.T0, 1)
            this.storeReg(instr.dest, MipsReg.T0)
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
            this.encoder.addImmediate(MipsReg.A0, MipsReg.Zero, 1)
            this.encoder.loadImm(MipsReg.A1, instr.intValue)
            this.emitCall("calloc")
            this.storeReg(instr.dest, MipsReg.V0)
            return
        }
        if opcode == MirOpcode.MoLoadField {
            this.loadReg(MipsReg.T0, instr.src1)
            this.loadIndirect(MipsReg.T0, MipsReg.T0, instr.intValue)
            this.storeReg(instr.dest, MipsReg.T0)
            return
        }
        if opcode == MirOpcode.MoStoreField {
            this.loadReg(MipsReg.T0, instr.src1)
            this.loadReg(MipsReg.T1, instr.src2)
            this.storeIndirect(MipsReg.T0, MipsReg.T1, instr.intValue)
            return
        }
        if opcode == MirOpcode.MoReturn {
            if instr.src1 >= 0 {
                this.loadReg(MipsReg.V0, instr.src1)
            } else {
                this.encoder.addImmediate(MipsReg.V0, MipsReg.Zero, 0)
            }
            this.emitEpilogue()
            return
        }
        this.backendError("mips 后端尚未实现该 MIR 指令：opcode=" + (string)opcode)
    }

    /* 条件跳转：条件不成立时跳过紧跟的无条件跳转 */
    branchSkipZero(function_node: MirFunction, register: int, target: string) {
        this.dataCounter += 1
        var skip = this.labelName(function_node, "skip" + (string)this.dataCounter)
        this.emitBranchNotEqual(register, MipsReg.Zero, skip)
        this.emitJump(this.labelName(function_node, target))
        this.emitter.bindLabel(skip)
    }

    branchSkipNonZero(function_node: MirFunction, register: int, target: string) {
        this.dataCounter += 1
        var skip = this.labelName(function_node, "skip" + (string)this.dataCounter)
        this.emitBranchEqual(register, MipsReg.Zero, skip)
        this.emitJump(this.labelName(function_node, target))
        this.emitter.bindLabel(skip)
    }

    emitBinaryRegs(instr: MirInstr) {
        this.loadReg(MipsReg.T0, instr.src1)
        this.loadReg(MipsReg.T1, instr.src2)
    }

    emitShiftRegs(instr: MirInstr) {
        this.loadReg(MipsReg.T0, instr.src1)
        if instr.src2 >= 0 {
            this.loadReg(MipsReg.T1, instr.src2)
        } else {
            this.encoder.loadImm(MipsReg.T1, instr.intValue)
        }
    }

    emitCompare(instr: MirInstr) {
        this.loadReg(MipsReg.T0, instr.src1)
        this.loadReg(MipsReg.T1, instr.src2)
        var compare_code = instr.intValue
        if compare_code == MirCompareOp.McEq {
            this.encoder.subRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.encoder.sltiuImmediate(MipsReg.T0, MipsReg.T0, 1)
        } else if compare_code == MirCompareOp.McNe {
            this.encoder.subRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.encoder.sltuRegs(MipsReg.T0, MipsReg.Zero, MipsReg.T0)
        } else if compare_code == MirCompareOp.McLt {
            this.encoder.sltRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
        } else if compare_code == MirCompareOp.McLe {
            this.encoder.sltRegs(MipsReg.T0, MipsReg.T1, MipsReg.T0)
            this.encoder.xorImmediate(MipsReg.T0, MipsReg.T0, 1)
        } else if compare_code == MirCompareOp.McGt {
            this.encoder.sltRegs(MipsReg.T0, MipsReg.T1, MipsReg.T0)
        } else {
            this.encoder.sltRegs(MipsReg.T0, MipsReg.T0, MipsReg.T1)
            this.encoder.xorImmediate(MipsReg.T0, MipsReg.T0, 1)
        }
        this.storeReg(instr.dest, MipsReg.T0)
    }

    emitCallInstruction(instr: MirInstr) {
        if instr.symbol == "__builtin_print" || instr.symbol == "__builtin_println" {
            this.emitBuiltinPrint(instr)
            return
        }
        var argument_count = this.encoder.argumentRegisterCount()
        if instr.arguments.length > argument_count {
            this.backendError("mips 调用实参超过 " + (string)argument_count +
                              " 个暂不支持：" + instr.symbol)
            return
        }
        var index = 0
        while index < instr.arguments.length {
            this.loadReg(this.encoder.argumentRegister(index), instr.arguments[index])
            index += 1
        }
        this.emitCall(instr.symbol)
        if instr.dest >= 0 {
            this.storeReg(instr.dest, MipsReg.V0)
        }
    }

    emitBuiltinPrint(instr: MirInstr) {
        var index = 0
        while index < instr.arguments.length {
            if index > 0 {
                this.encoder.addImmediate(MipsReg.A0, MipsReg.Zero, 32)
                this.emitCall("putchar")
            }
            this.loadReg(MipsReg.A0, instr.arguments[index])
            this.emitCall("puts")
            index += 1
        }
        if instr.symbol == "__builtin_println" {
            this.encoder.addImmediate(MipsReg.A0, MipsReg.Zero, 10)
            this.emitCall("putchar")
        }
        if instr.dest >= 0 {
            this.encoder.addImmediate(MipsReg.V0, MipsReg.Zero, 0)
            this.storeReg(instr.dest, MipsReg.V0)
        }
    }

    /* 字段访问：偏移超出 16 位有符号范围时先算地址 */
    loadIndirect(target_register: int, base_register: int, offset: int) {
        if offset >= -32768 && offset <= 32767 {
            this.encoder.loadWord(target_register, base_register, offset)
            return
        }
        this.encoder.loadImm(MipsReg.T2, offset)
        this.encoder.addRegs(MipsReg.T2, base_register, MipsReg.T2)
        this.encoder.loadWord(target_register, MipsReg.T2, 0)
    }

    storeIndirect(base_register: int, source_register: int, offset: int) {
        if offset >= -32768 && offset <= 32767 {
            this.encoder.storeWord(source_register, base_register, offset)
            return
        }
        this.encoder.loadImm(MipsReg.T2, offset)
        this.encoder.addRegs(MipsReg.T2, base_register, MipsReg.T2)
        this.encoder.storeWord(source_register, MipsReg.T2, 0)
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
        if this.is64 {
            var writer64 = new MipsElf64Writer(this)
            return writer64.writeObject(path)
        }
        var writer32 = new MipsElf32Writer(this)
        return writer32.writeObject(path)
    }

    writeExecutable(path: string): bool {
        if this.is64 {
            var exec64 = new MipsExec64Writer(this)
            return exec64.write(path)
        }
        var exec32 = new MipsExec32Writer(this)
        return exec32.write(path)
    }

    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int {
        return 0
    }

    resolveLocalLabels() {
        this.resolveBranchFixups()
    }

    /* ---------------------------------------------------------------- 符号表准备 */

    /* .rel.text 的实际条目数：取地址的一对指令要占两条重定位 */
    relocationEntryCount(): int {
        var count = 0
        for relocation in this.relocations {
            if relocation.kind == MipsRelocKind.MrkAddress {
                count += 2
            } else {
                count += 1
            }
        }
        return count
    }

    /* 符号表三类名字（局部数据标签 / 全局函数 / 未定义导入），
     * 供 ELF32 / ELF64 两个写出器共用。 */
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

/* ---------------------------------------------------------------- ELF32 目标文件 */

/* ELF32 节索引（与节表顺序一致） */
export enum MipsSec32: int {
    SecNull = 0,
    SecText = 1,
    SecRelText = 2,
    SecRodata = 3,
    SecSymtab = 4,
    SecStrtab = 5,
    SecShstrtab = 6
}

export class MipsElf32Writer {
    var code: MipsCodeGenerator

    init(code: MipsCodeGenerator) {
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
        var rela_size = this.code.relocationEntryCount() * 8
        var rodata_size = this.code.dataEmitter.length()
        var symtab_size = symbol_count * 16
        var text_offset = 52
        var rel_offset = align_up(text_offset + text_size, 4)
        var rodata_offset = align_up(rel_offset + rela_size, 4)
        var symtab_offset = align_up(rodata_offset + rodata_size, 4)
        var strtab_offset = symtab_offset + symtab_size
        var shstrtab_offset = strtab_offset + strtab.size()
        var section_header_offset = align_up(shstrtab_offset + shstrtab.size(), 4)

        var out = new PeBuffer()
        /* ELF32 头 */
        out.writeU8(0x7F)
        out.writeAscii("ELF")
        out.writeU8(1)                  /* EI_CLASS：32 位 */
        out.writeU8(1)                  /* EI_DATA：小端 */
        out.writeU8(1)                  /* EI_VERSION */
        out.writeU8(0)                  /* EI_OSABI */
        out.writeU8(0)
        out.writeZeros(7)
        out.writeU16(1)                 /* ET_REL */
        out.writeU16(8)                 /* EM_MIPS */
        out.writeU32(1)                 /* e_version */
        out.writeU32(0)                 /* e_entry */
        out.writeU32(0)                 /* e_phoff */
        out.writeU32(section_header_offset)
        out.writeU32(0x70001000)        /* e_flags：MIPS32 r2 + O32 */
        out.writeU16(52)                /* e_ehsize */
        out.writeU16(0)                 /* e_phentsize */
        out.writeU16(0)                 /* e_phnum */
        out.writeU16(40)                /* e_shentsize */
        out.writeU16(7)                 /* e_shnum */
        out.writeU16(MipsSec32.SecShstrtab)

        /* .text */
        out.fillTo(text_offset)
        out.writeBytesSequence(this.code.emitter.bytes())
        /* .rel.text */
        out.fillTo(rel_offset)
        for relocation in this.code.relocations {
            var symbol_index = this.symbolIndex(relocation.symbol, local_names, global_names,
                                                external_names)
            if relocation.kind == MipsRelocKind.MrkCall {
                out.writeU32(relocation.offset)
                out.writeU32((symbol_index << 8) | MipsReloc.Reloc26)
                continue
            }
            if relocation.kind == MipsRelocKind.MrkAddress {
                /* lui（HI16）与 addiu（LO16）各一条重定位，必须相邻 */
                out.writeU32(relocation.offset)
                out.writeU32((symbol_index << 8) | MipsReloc.RelocHi16)
                out.writeU32(relocation.offset + 4)
                out.writeU32((symbol_index << 8) | MipsReloc.RelocLo16)
                continue
            }
            if relocation.kind == MipsRelocKind.MrkData32 {
                out.writeU32(relocation.offset)
                out.writeU32((symbol_index << 8) | MipsReloc.Reloc32)
                continue
            }
            out.writeU32(relocation.offset)
            out.writeU32((symbol_index << 8) | MipsReloc.Reloc32)
        }
        /* .rodata */
        out.fillTo(rodata_offset)
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        /* .symtab */
        out.fillTo(symtab_offset)
        mips_write_symbol32(out, 0, 0, 0, 0, 0)
        var local_index = 0
        while local_index < local_names.length {
            var label_value = this.code.dataEmitter.labelOffset(local_names[local_index])
            mips_write_symbol32(out, name_offsets[local_index + 1], label_value, 1,
                                MipsSec32.SecRodata, 0)
            local_index += 1
        }
        var global_index = 0
        while global_index < global_names.length {
            var function_value = this.code.functionOffsets[global_names[global_index]]
            mips_write_symbol32(out, name_offsets[local_end + global_index], function_value,
                                2, MipsSec32.SecText, 1)
            global_index += 1
        }
        var external_index = 0
        while external_index < external_names.length {
            mips_write_symbol32(out, name_offsets[local_end + global_names.length + external_index],
                                0, 2, 0, 1)
            external_index += 1
        }
        out.fillTo(strtab_offset)
        out.writeBytesSequence(strtab.data.bytes())
        out.fillTo(shstrtab_offset)
        out.writeBytesSequence(shstrtab.data.bytes())
        /* 节表 */
        out.fillTo(section_header_offset)
        mips_write_section32(out, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        mips_write_section32(out, section_name_offsets[0], 1, 0x6, text_offset, text_size,
                             0, 0, 4, 0)
        mips_write_section32(out, section_name_offsets[1], 9, 0, rel_offset, rela_size,
                             MipsSec32.SecSymtab, MipsSec32.SecText, 4, 8)
        mips_write_section32(out, section_name_offsets[2], 1, 0x2, rodata_offset, rodata_size,
                             0, 0, 4, 0)
        mips_write_section32(out, section_name_offsets[3], 2, 0, symtab_offset, symtab_size,
                             MipsSec32.SecStrtab, local_end, 4, 16)
        mips_write_section32(out, section_name_offsets[4], 3, 0, strtab_offset, strtab.size(),
                             0, 0, 1, 0)
        mips_write_section32(out, section_name_offsets[5], 3, 0, shstrtab_offset,
                             shstrtab.size(), 0, 0, 1, 0)
        fs.write_bytes(path, out.data)
        return true
    }

    /* 符号名 → .symtab 下标（1 起，0 是 NULL 符号） */
    symbolIndex(symbol: string, local_names: Vector<string>, global_names: Vector<string>,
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
}

/* 16 字节的 ELF32 符号表项 */
export function mips_write_symbol32(out: PeBuffer, name_offset: int, value: int, symbol_type: int,
                             section_index: int, bind: int) {
    out.writeU32(name_offset)
    out.writeU32(value)
    out.writeU32(0)
    out.writeU8(((bind & 15) << 4) | (symbol_type & 15))
    out.writeU8(0)
    out.writeU16(section_index)
}

/* 40 字节的 ELF32 节表项 */
export function mips_write_section32(out: PeBuffer, name_offset: int, section_type: int, flags: int,
                              offset: int, size: int, link: int, info: int,
                              alignment: int, entry_size: int) {
    out.writeU32(name_offset)
    out.writeU32(section_type)
    out.writeU32(flags)
    out.writeU32(0)
    out.writeU32(offset)
    out.writeU32(size)
    out.writeU32(link)
    out.writeU32(info)
    out.writeU32(alignment)
    out.writeU32(entry_size)
}

/* ---------------------------------------------------------------- ELF64 目标文件 */

export class MipsElf64Writer {
    var code: MipsCodeGenerator

    init(code: MipsCodeGenerator) {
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
        out.writeU16(8)                 /* EM_MIPS */
        out.writeU32(1)
        out.writeU64(0)
        out.writeU64(0)
        out.writeU64(section_header_offset)
        out.writeU32(0x80000000)        /* e_flags：MIPS64 r2（n64） */
        out.writeU16(64)
        out.writeU16(0)
        out.writeU16(0)
        out.writeU16(64)
        out.writeU16(7)
        out.writeU16(MipsSec32.SecShstrtab)

        out.fillTo(text_offset)
        out.writeBytesSequence(this.code.emitter.bytes())
        out.fillTo(rel_offset)
        for relocation in this.code.relocations {
            var symbol_index = mips_symbol_index(relocation.symbol, local_names, global_names,
                                                 external_names)
            if relocation.kind == MipsRelocKind.MrkCall {
                out.writeU64(relocation.offset)
                out.writeU64((symbol_index << 32) | MipsReloc.Reloc26)
                continue
            }
            if relocation.kind == MipsRelocKind.MrkAddress {
                out.writeU64(relocation.offset)
                out.writeU64((symbol_index << 32) | MipsReloc.RelocHi16)
                out.writeU64(relocation.offset + 4)
                out.writeU64((symbol_index << 32) | MipsReloc.RelocLo16)
                continue
            }
            if relocation.kind == MipsRelocKind.MrkData64 {
                out.writeU64(relocation.offset)
                out.writeU64((symbol_index << 32) | MipsReloc.Reloc64)
                continue
            }
            out.writeU64(relocation.offset)
            out.writeU64((symbol_index << 32) | MipsReloc.Reloc32)
        }
        out.fillTo(rodata_offset)
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        out.fillTo(symtab_offset)
        mips_write_symbol64(out, 0, 0, 0, 0, 0)
        var local_index = 0
        while local_index < local_names.length {
            var label_value = this.code.dataEmitter.labelOffset(local_names[local_index])
            mips_write_symbol64(out, name_offsets[local_index + 1], label_value, 1,
                                MipsSec32.SecRodata, 0)
            local_index += 1
        }
        var global_index = 0
        while global_index < global_names.length {
            mips_write_symbol64(out, name_offsets[local_end + global_index],
                                this.code.functionOffsets[global_names[global_index]], 2,
                                MipsSec32.SecText, 1)
            global_index += 1
        }
        var external_index = 0
        while external_index < external_names.length {
            mips_write_symbol64(out, name_offsets[local_end + global_names.length + external_index],
                                0, 2, 0, 1)
            external_index += 1
        }
        out.fillTo(strtab_offset)
        out.writeBytesSequence(strtab.data.bytes())
        out.fillTo(shstrtab_offset)
        out.writeBytesSequence(shstrtab.data.bytes())
        out.fillTo(section_header_offset)
        mips_write_section64(out, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        mips_write_section64(out, section_name_offsets[0], 1, 0x6, text_offset, text_size,
                             0, 0, 4, 0)
        mips_write_section64(out, section_name_offsets[1], 9, 0, rel_offset, rela_size,
                             MipsSec32.SecSymtab, MipsSec32.SecText, 8, 16)
        mips_write_section64(out, section_name_offsets[2], 1, 0x2, rodata_offset, rodata_size,
                             0, 0, 8, 0)
        mips_write_section64(out, section_name_offsets[3], 2, 0, symtab_offset, symtab_size,
                             MipsSec32.SecStrtab, local_end, 8, 24)
        mips_write_section64(out, section_name_offsets[4], 3, 0, strtab_offset, strtab.size(),
                             0, 0, 1, 0)
        mips_write_section64(out, section_name_offsets[5], 3, 0, shstrtab_offset,
                             shstrtab.size(), 0, 0, 1, 0)
        fs.write_bytes(path, out.data)
        return true
    }
}

/* 符号名 → .symtab 下标（ELF32/64 共用） */
export function mips_symbol_index(symbol: string, local_names: Vector<string>,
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

/* 24 字节的 ELF64 符号表项 */
export function mips_write_symbol64(out: PeBuffer, name_offset: int, value: int, symbol_type: int,
                             section_index: int, bind: int) {
    out.writeU32(name_offset)
    out.writeU8(((bind & 15) << 4) | (symbol_type & 15))
    out.writeU8(0)
    out.writeU16(section_index)
    out.writeU64(value)
    out.writeU64(0)
}

/* 64 字节的 ELF64 节表项 */
export function mips_write_section64(out: PeBuffer, name_offset: int, section_type: int, flags: int,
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

/* 入口函数符号：优先根包 main */
export function mips_main_symbol(code: MipsCodeGenerator): string {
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

/* 把 .text 内的重定位算成绝对地址写死，返回是否全部解析成功。
 * 基址固定为 0x10000，函数在 .text、字符串在 .rodata。 */
export function mips_apply_relocations(code: MipsCodeGenerator, text_offset: int,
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
            code.backendError("mips 可执行文件不支持外部符号 '" + relocation.symbol +
                              "'（请用 --emit=obj 生成目标文件后与运行时链接）")
            return false
        }
        if relocation.kind == MipsRelocKind.MrkCall {
            var word = code.emitter.buffer.getUint32(relocation.offset)
            code.emitter.patchInt32(relocation.offset,
                                    (word & 0xFC000000) | ((target >> 2) & 0x3FFFFFF))
            continue
        }
        if relocation.kind == MipsRelocKind.MrkData32 {
            code.emitter.patchInt32(relocation.offset, target & 0xFFFFFFFF)
            continue
        }
        if relocation.kind == MipsRelocKind.MrkData64 {
            code.emitter.patchInt32(relocation.offset, target & 0xFFFFFFFF)
            code.emitter.patchInt32(relocation.offset + 4, (target >> 32) & 0xFFFFFFFF)
            continue
        }
        /* 地址对：lui 取高 16 位（含进位补偿），addiu 取低 16 位 */
        var high = ((target + 0x8000) >> 16) & 0xFFFF
        var low = target & 0xFFFF
        var upper_word = code.emitter.buffer.getUint32(relocation.offset)
        code.emitter.patchInt32(relocation.offset,
                                (upper_word & 0xFFFF0000) | high)
        var lower_word = code.emitter.buffer.getUint32(relocation.offset + 4)
        code.emitter.patchInt32(relocation.offset + 4,
                                (lower_word & 0xFFFF0000) | low)
    }
    return true
}

/* mips32 静态可执行文件（ELF32） */
export class MipsExec32Writer {
    var code: MipsCodeGenerator
    var imageBase: int = 0x10000

    init(code: MipsCodeGenerator) {
        this.code = code
    }

    write(path: string): bool {
        var global_names: Vector<string> = []
        for global_name in this.code.globalInitials.keys() {
            global_names.push(global_name)
        }
        var data_size = global_names.length * 4
        var start_offset = align_up(52 + 32, 16)
        var start_size = 20
        var text_offset = start_offset + start_size
        var text_size = this.code.emitter.length()
        var rodata_offset = text_offset + text_size
        var rodata_size = this.code.dataEmitter.length()
        var data_offset = rodata_offset + rodata_size
        var file_size = data_offset + data_size
        var memory_size = align_up(file_size, 0x1000)

        var main_name = mips_main_symbol(this.code)
        if main_name.length == 0 {
            this.code.backendError("mips 可执行文件找不到入口函数 main")
            return false
        }
        if !mips_apply_relocations(this.code, text_offset, rodata_offset, this.imageBase) {
            return false
        }
        var main_address = this.imageBase + text_offset +
                           this.code.functionOffsets[main_name]

        var out = new PeBuffer()
        out.writeU8(0x7F)
        out.writeAscii("ELF")
        out.writeU8(1)                  /* 32 位 */
        out.writeU8(1)                  /* 小端 */
        out.writeU8(1)
        out.writeU8(0)
        out.writeU8(0)
        out.writeZeros(7)
        out.writeU16(2)                 /* ET_EXEC */
        out.writeU16(8)                 /* EM_MIPS */
        out.writeU32(1)
        out.writeU32(this.imageBase + start_offset)   /* e_entry：_start 桩 */
        out.writeU32(52)                /* e_phoff */
        out.writeU32(0)                 /* e_shoff */
        out.writeU32(0x70001000)        /* MIPS32 r2 + O32 */
        out.writeU16(52)
        out.writeU16(32)
        out.writeU16(1)
        out.writeU16(0)
        out.writeU16(0)
        out.writeU16(0)
        /* 程序头：单 PT_LOAD，R+W+X */
        out.writeU32(1)                 /* PT_LOAD */
        out.writeU32(0)                 /* p_offset */
        out.writeU32(this.imageBase)    /* p_vaddr */
        out.writeU32(this.imageBase)    /* p_paddr */
        out.writeU32(file_size)
        out.writeU32(memory_size)
        out.writeU32(7)                 /* R|W|X */
        out.writeU32(0x1000)

        out.fillTo(start_offset)
        /* 桩：jal main / nop / addu a0, v0, zero / li v0, 4001 / syscall */
        out.writeU32((3 << 26) | ((main_address >> 2) & 0x3FFFFFF))
        out.writeU32(0)
        out.writeU32(this.code.encoder.rtype(0, MipsReg.V0, MipsReg.Zero, MipsReg.A0, 0, 0x21))
        out.writeU32(this.code.encoder.itype(0x0D, MipsReg.Zero, MipsReg.V0, 4001))
        out.writeU32(0x0000000C)
        out.writeBytesSequence(this.code.emitter.bytes())
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        var data_index = 0
        while data_index < global_names.length {
            out.writeU32(this.code.globalInitials[global_names[data_index]])
            data_index += 1
        }
        fs.write_bytes(path, out.data)
        return true
    }
}

/* mips64 静态可执行文件（ELF64，n64） */
export class MipsExec64Writer {
    var code: MipsCodeGenerator
    var imageBase: int = 0x10000

    init(code: MipsCodeGenerator) {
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
        var text_offset = align_up(start_offset + start_size, 4)
        var text_size = this.code.emitter.length()
        var rodata_offset = text_offset + text_size
        var rodata_size = this.code.dataEmitter.length()
        var data_offset = rodata_offset + rodata_size
        var file_size = data_offset + data_size
        var memory_size = align_up(file_size, 0x1000)

        var main_name = mips_main_symbol(this.code)
        if main_name.length == 0 {
            this.code.backendError("mips64 可执行文件找不到入口函数 main")
            return false
        }
        if !mips_apply_relocations(this.code, text_offset, rodata_offset, this.imageBase) {
            return false
        }
        var main_address = this.imageBase + text_offset +
                           this.code.functionOffsets[main_name]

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
        out.writeU16(8)                 /* EM_MIPS */
        out.writeU32(1)
        out.writeU64(this.imageBase + start_offset)
        out.writeU64(64)                /* e_phoff */
        out.writeU64(0)
        out.writeU32(0x80000000)        /* MIPS64 r2 */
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
        /* 桩：jal main / nop / daddu a0, v0, zero / li v0, 5057 / syscall */
        out.writeU32((3 << 26) | ((main_address >> 2) & 0x3FFFFFF))
        out.writeU32(0)
        out.writeU32(this.code.encoder.rtype(0, MipsReg.V0, MipsReg.Zero, MipsReg.A0, 0, 0x2D))
        out.writeU32(this.code.encoder.itype(0x0D, MipsReg.Zero, MipsReg.V0, 5057))
        out.writeU32(0x0000000C)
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
