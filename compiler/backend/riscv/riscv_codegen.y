// ============================================================================
// compiler / backend —— riscv（RV64）代码生成器
//
// 目标：ELF64 可重定位目标文件（EM_RISCV，LP64 ABI）。
//
// 第一版策略（与 x64 后端同构，正确优先）：
//   * 每个虚拟寄存器一个 8 字节栈槽：-8*(vreg+1)，基址 s0；
//   * 序言：addi sp,sp,-16 / sd ra,8(sp) / sd s0,0(sp) / addi s0,sp,16 / addi sp,sp,-frame；
//     尾声：addi sp,s0,-16 / ld ra,8(sp) / ld s0,0(sp) / addi sp,sp,16 / jalr zero,0(ra)；
//     frame 向上对齐到 16，保证调用点 sp 仍然 16 字节对齐；
//   * 运算统一走 t0/t1 中转，指令直接编码（见 riscv_encoder.y），不生成汇编文本；
//   * 调用遵循 LP64：a0-a7 传参、a0 返回；外部导入就是 ELF 未定义符号；
//   * 字符串常量写 .rodata（C 字符串），用 auipc + addi（%pcrel_hi/%pcrel_lo）取地址。
//
// 重定位模型：
//   * 函数内标签（分支/jal）在函数体结束、标签齐备后自行回填，不产生重定位；
//   * 跨符号引用（call 外部/内部函数、字符串地址）登记 R_RISCV_CALL /
//     R_RISCV_PCREL_HI20 + R_RISCV_PCREL_LO12_I，最终写进 .rela.text；
//     其中 PCREL_LO12_I 的符号是 auipc 所在位置的局部标签（psABI 的要求）。
//
// 输出两种形态：
//   * writeObject      → ET_REL 目标文件（带 .rela.text / .symtab，交给外部链接器）；
//   * writeExecutable  → ET_EXEC 静态可执行文件（单 PT_LOAD + _start 桩，
//                        基址 0x10000，重定位在写盘前算成立即数写死）。
// ============================================================================


/* 编译期常量集中到 enum：旧编译器会把顶层 const 的初始化展开进同一个
 * 全局初始化函数且不回收临时槽，数量过多会触发 254 上限；
 * enum 成员是编译期常量，不占运行时全局。 */
import "backend" { ByteEmitter, MirCodeGenerator }
import "linker" { PeBuffer }
import "mir" { MirCompareOp, MirFunction, MirInstr, MirOpcode }
import "semantic" { SemanticContext, align_up }

export var RVJ_BRANCH: int
export var RVJ_JAL: int
export var RVS_TEXT: int
export var RVS_RODATA: int
export var RVS_SYMTAB: int
export var RVS_STRTAB: int
export var RVS_SHSTRTAB: int

function init() {
    RVJ_BRANCH = 0
    RVJ_JAL = 1
    RVS_TEXT = 1
    RVS_RODATA = 3
    RVS_SYMTAB = 4
    RVS_STRTAB = 5
    RVS_SHSTRTAB = 6
}

import "fs"
import "strconv"

/* 函数内跳转回填种类 */

/* 符号表里的节索引（与 writeObject 的节表一致） */

export class RiscvBranchFixup {
    var position: int = 0
    var baseWord: int = 0
    var kind: int = RVJ_BRANCH
    var label: string = ""

    init(position: int, base_word: int, kind: int, label: string) {
        this.position = position
        this.baseWord = base_word
        this.kind = kind
        this.label = label
    }
}

export class RiscvRelocation {
    /* 相对 .text 起点的字节偏移 */
    var offset: int = 0
    /* R_RISCV_* 类型 */
    var kind: int = RV_RELOC_NONE
    var symbol: string = ""
    var addend: int = 0

    init(offset: int, kind: int, symbol: string, addend: int) {
        this.offset = offset
        this.kind = kind
        this.symbol = symbol
        this.addend = addend
    }
}

export class RiscvCodeGenerator implements MirCodeGenerator {
    var context: SemanticContext
    var errors: int = 0
    var emitter: ByteEmitter
    var dataEmitter: ByteEmitter
    var encoder: RiscvEncoder
    /* 函数符号 → .text 内偏移 */
    var functionOffsets: Map<string, int>
    /* 字符串内容 → .rodata 局部标签（同内容去重） */
    var stringCache: Map<string, string>
    var dataCounter: int = 0
    /* 当前函数的栈帧大小 */
    var currentFrame: int = 0
    /* 函数内分支/jal 的回填记录 */
    var branchFixups: Vector<RiscvBranchFixup>
    /* 需要写进 .rela.text 的重定位 */
    var relocations: Vector<RiscvRelocation>
    /* %pcrel_lo12 目标：auipc 所在位置的局部符号（名字 → .text 偏移） */
    var localSymbols: Map<string, int>
    var localSymbolOrder: Vector<string>
    var internalCounter: int = 0
    /* 全局变量初值表：符号名 → 8 字节初值（可执行文件的 .data 段使用） */
    var globalInitials: Map<string, int>

    init(context: SemanticContext, enable_registers: bool) {
        this.context = context
        this.errors = 0
        this.emitter = new ByteEmitter()
        this.dataEmitter = new ByteEmitter()
        this.encoder = new RiscvEncoder(this.emitter)
        this.functionOffsets = new Map<string, int>()
        this.stringCache = new Map<string, string>()
        this.dataCounter = 0
        this.currentFrame = 0
        this.branchFixups = []
        this.relocations = []
        this.localSymbols = new Map<string, int>()
        this.localSymbolOrder = []
        this.internalCounter = 0
        this.globalInitials = new Map<string, int>()
    }

    /* 登记一个全局变量及其整数初值（同一符号只登记一次，与 x64 后端一致）。 */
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
        this.context.bag.error(this.context.currentSource, 0, 0, "B0033", message)
    }

    /* ---------------------------------------------------------------- 栈槽 */

    /* vreg → 栈槽偏移（相对 s0）。 */
    slotOffset(register: int): int {
        return -8 * (register + 1)
    }

    /* vreg → 目标寄存器 */
    loadReg(target_register: int, register: int) {
        var offset = this.slotOffset(register)
        if offset >= -2048 {
            this.encoder.loadDouble(target_register, RV_S0, offset)
            return
        }
        /* 槽位超出 12 位立即数范围：先算出地址再取 */
        this.encoder.loadConst(RV_T2, offset)
        this.encoder.addRegs(RV_T2, RV_S0, RV_T2)
        this.encoder.loadDouble(target_register, RV_T2, 0)
    }

    /* 源寄存器 → vreg */
    storeReg(register: int, source_register: int) {
        var offset = this.slotOffset(register)
        if offset >= -2048 {
            this.encoder.storeDouble(source_register, RV_S0, offset)
            return
        }
        this.encoder.loadConst(RV_T2, offset)
        this.encoder.addRegs(RV_T2, RV_S0, RV_T2)
        this.encoder.storeDouble(source_register, RV_T2, 0)
    }

    /* ---------------------------------------------------------------- 序言/尾声 */

    /* sp += amount（amount 可能超出 12 位立即数范围） */
    adjustStack(amount: int) {
        if amount >= -2048 && amount <= 2047 {
            this.encoder.addiImm(RV_SP, RV_SP, amount)
            return
        }
        this.encoder.loadConst(RV_T0, amount)
        this.encoder.addRegs(RV_SP, RV_SP, RV_T0)
    }

    emitPrologue(frame: int) {
        this.adjustStack(-16)
        this.encoder.storeDouble(RV_RA, RV_SP, 8)
        this.encoder.storeDouble(RV_S0, RV_SP, 0)
        this.encoder.addiImm(RV_S0, RV_SP, 16)
        if frame > 0 {
            this.adjustStack(-frame)
        }
    }

    emitEpilogue() {
        this.encoder.addiImm(RV_SP, RV_S0, -16)
        this.encoder.loadDouble(RV_RA, RV_SP, 8)
        this.encoder.loadDouble(RV_S0, RV_SP, 0)
        this.encoder.addiImm(RV_SP, RV_SP, 16)
        this.encoder.ret()
    }

    /* ---------------------------------------------------------------- 发射辅助 */

    /* B 型分支：先发偏移 0 的基字，函数体结束后回填 */
    emitBranch(funct3: int, left_register: int, right_register: int, label: string) {
        var position = this.emitter.position()
        var base_word = this.encoder.encodeB(0, right_register, left_register, funct3)
        this.encoder.word(base_word)
        this.branchFixups.push(new RiscvBranchFixup(position, base_word, RVJ_BRANCH, label))
    }

    /* jal：函数内无条件跳转（±1MB 范围足够） */
    emitJump(label: string) {
        var position = this.emitter.position()
        var base_word = this.encoder.encodeJ(0, RV_ZERO)
        this.encoder.word(base_word)
        this.branchFixups.push(new RiscvBranchFixup(position, base_word, RVJ_JAL, label))
    }

    /* 调用外部/内部符号：auipc ra,%pcrel_hi / jalr ra,%pcrel_lo(ra) + R_RISCV_CALL */
    emitCall(symbol: string) {
        var position = this.emitter.position()
        this.encoder.auipcImm(RV_RA, 0)
        this.encoder.jalrReg(RV_RA, RV_RA, 0)
        this.relocations.push(new RiscvRelocation(position, RV_RELOC_CALL, symbol, 0))
    }

    /* 取数据标签地址：auipc + addi（%pcrel_hi + %pcrel_lo） */
    emitAddressOf(label: string, target_register: int) {
        var high_position = this.emitter.position()
        this.encoder.auipcImm(target_register, 0)
        this.relocations.push(new RiscvRelocation(high_position, RV_RELOC_PCREL_HI20, label, 0))
        /* %pcrel_lo12 引用的是 auipc 那条指令所在位置的局部符号 */
        this.internalCounter += 1
        var aux_label = ".Lpcrel_" + (string)this.internalCounter
        this.localSymbols.set(aux_label, high_position)
        this.localSymbolOrder.push(aux_label)
        var low_position = this.emitter.position()
        this.encoder.addiImm(target_register, target_register, 0)
        this.relocations.push(new RiscvRelocation(low_position, RV_RELOC_PCREL_LO12_I, aux_label, 0))
    }

    /* 字段访问：offset 可能超出 12 位立即数范围 */
    loadIndirect(target_register: int, base_register: int, offset: int) {
        if offset >= -2048 && offset <= 2047 {
            this.encoder.loadDouble(target_register, base_register, offset)
            return
        }
        this.encoder.loadConst(RV_T2, offset)
        this.encoder.addRegs(RV_T2, base_register, RV_T2)
        this.encoder.loadDouble(target_register, RV_T2, 0)
    }

    storeIndirect(base_register: int, source_register: int, offset: int) {
        if offset >= -2048 && offset <= 2047 {
            this.encoder.storeDouble(source_register, base_register, offset)
            return
        }
        this.encoder.loadConst(RV_T2, offset)
        this.encoder.addRegs(RV_T2, base_register, RV_T2)
        this.encoder.storeDouble(source_register, RV_T2, 0)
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
        var local_bytes = function_node.registerCount * 8
        var frame = align_up(local_bytes, 16)
        if frame < 16 {
            frame = 16
        }
        this.currentFrame = frame
        this.emitPrologue(frame)
        /* 形参按 LP64 从 a0-a7 落进各自的栈槽 */
        var parameter_index = 0
        while parameter_index < function_node.parameters.length {
            if parameter_index < 8 {
                this.storeReg(function_node.parameters[parameter_index], RV_A0 + parameter_index)
            } else {
                this.backendError("riscv 后端暂不支持超过 8 个形参：" + function_node.symbolName)
            }
            parameter_index += 1
        }
        for instr in function_node.instructions {
            this.emitInstruction(function_node, instr)
        }
        /* 兜底返回（正常情况下不可达） */
        this.encoder.addiImm(RV_A0, RV_ZERO, 0)
        this.emitEpilogue()
        this.resolveBranchFixups()
    }

    labelName(function_node: MirFunction, label: string): string {
        return function_node.symbolName + "$" + label
    }

    /* 函数体内分支/jal 的偏移回填（幂等：基字里不含旧偏移） */
    resolveBranchFixups() {
        for fixup in this.branchFixups {
            var target = this.emitter.labelOffset(fixup.label)
            if target < 0 {
                this.backendError("riscv 后端找不到跳转标签：" + fixup.label)
                continue
            }
            var delta = target - fixup.position
            var word = fixup.baseWord
            if fixup.kind == RVJ_BRANCH {
                word = this.encoder.insertBImm(fixup.baseWord, delta)
            } else {
                word = this.encoder.insertJImm(fixup.baseWord, delta)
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
            this.loadReg(RV_T0, instr.src1)
            /* 条件不成立时跳过后面那条 jal */
            this.internalCounter += 1
            var zero_skip = this.labelName(function_node, "brskip" + (string)this.internalCounter)
            this.emitBranch(RV_F3_BRANCH_NE, RV_T0, RV_ZERO, zero_skip)
            this.emitJump(this.labelName(function_node, instr.target))
            this.emitter.bindLabel(zero_skip)
            return
        }
        if opcode == MirOpcode.MoJumpIfNotZero {
            this.loadReg(RV_T0, instr.src1)
            this.internalCounter += 1
            var nonzero_skip = this.labelName(function_node, "brskip" + (string)this.internalCounter)
            this.emitBranch(RV_F3_ADD_SUB, RV_T0, RV_ZERO, nonzero_skip)
            this.emitJump(this.labelName(function_node, instr.target))
            this.emitter.bindLabel(nonzero_skip)
            return
        }
        if opcode == MirOpcode.MoConstInt {
            this.encoder.loadConst(RV_T0, instr.intValue)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoConstFloat {
            /* 浮点常量先按位当作 64 位整数落槽（字面量的位模式） */
            var bits = strconv.f64_bits(instr.floatValue)
            this.encoder.loadConst(RV_T0, bits)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoConstString {
            var label = this.internString(instr.textValue)
            this.emitAddressOf(label, RV_T0)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoMove {
            this.loadReg(RV_T0, instr.src1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoAdd {
            this.emitBinaryRegs(instr)
            this.encoder.addRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoSub {
            this.emitBinaryRegs(instr)
            this.encoder.subRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoMul {
            this.emitBinaryRegs(instr)
            this.encoder.mulRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoDiv {
            this.emitBinaryRegs(instr)
            this.encoder.divRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoMod {
            this.emitBinaryRegs(instr)
            this.encoder.remRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoBitAnd {
            this.emitBinaryRegs(instr)
            this.encoder.andRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoBitOr {
            this.emitBinaryRegs(instr)
            this.encoder.orRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoBitXor {
            this.emitBinaryRegs(instr)
            this.encoder.xorRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoShl {
            this.emitShiftRegs(instr)
            this.encoder.sllRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoShr {
            this.emitShiftRegs(instr)
            this.encoder.sraRegs(RV_T0, RV_T0, RV_T1)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoNeg {
            this.loadReg(RV_T0, instr.src1)
            this.encoder.negReg(RV_T0, RV_T0)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoBitNot {
            this.loadReg(RV_T0, instr.src1)
            this.encoder.notReg(RV_T0, RV_T0)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoLogicalNot {
            this.loadReg(RV_T0, instr.src1)
            this.encoder.sltiuImm(RV_T0, RV_T0, 1)
            this.storeReg(instr.dest, RV_T0)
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
            /* calloc(1, 对象大小)：零初始化对象块，字段默认值随后由 StoreField 写入 */
            this.encoder.addiImm(RV_A0, RV_ZERO, 1)
            this.encoder.loadConst(RV_A1, instr.intValue)
            this.emitCall("calloc")
            this.storeReg(instr.dest, RV_A0)
            return
        }
        if opcode == MirOpcode.MoLoadField {
            this.loadReg(RV_T0, instr.src1)
            this.loadIndirect(RV_T0, RV_T0, instr.intValue)
            this.storeReg(instr.dest, RV_T0)
            return
        }
        if opcode == MirOpcode.MoStoreField {
            this.loadReg(RV_T0, instr.src1)
            this.loadReg(RV_T1, instr.src2)
            this.storeIndirect(RV_T0, RV_T1, instr.intValue)
            return
        }
        if opcode == MirOpcode.MoReturn {
            if instr.src1 >= 0 {
                this.loadReg(RV_A0, instr.src1)
            } else {
                this.encoder.addiImm(RV_A0, RV_ZERO, 0)
            }
            this.emitEpilogue()
            return
        }
        this.backendError("riscv 后端尚未实现该 MIR 指令：opcode=" + (string)opcode)
    }

    /* 二元运算的公共前奏：t0 = src1, t1 = src2 */
    emitBinaryRegs(instr: MirInstr) {
        this.loadReg(RV_T0, instr.src1)
        this.loadReg(RV_T1, instr.src2)
    }

    /* 移位：src2 为 -1 时移位量是强度削弱折出来的立即数 */
    emitShiftRegs(instr: MirInstr) {
        this.loadReg(RV_T0, instr.src1)
        if instr.src2 >= 0 {
            this.loadReg(RV_T1, instr.src2)
        } else {
            this.encoder.loadConst(RV_T1, instr.intValue)
        }
    }

    /* 比较：结果 0/1 */
    emitCompare(instr: MirInstr) {
        this.loadReg(RV_T0, instr.src1)
        this.loadReg(RV_T1, instr.src2)
        var compare_code = instr.intValue
        if compare_code == MirCompareOp.McEq {
            this.encoder.subRegs(RV_T0, RV_T0, RV_T1)
            this.encoder.sltiuImm(RV_T0, RV_T0, 1)
        } else if compare_code == MirCompareOp.McNe {
            this.encoder.subRegs(RV_T0, RV_T0, RV_T1)
            this.encoder.sltuRegs(RV_T0, RV_ZERO, RV_T0)
        } else if compare_code == MirCompareOp.McLt {
            this.encoder.sltRegs(RV_T0, RV_T0, RV_T1)
        } else if compare_code == MirCompareOp.McLe {
            this.encoder.sltRegs(RV_T0, RV_T1, RV_T0)
            this.encoder.xoriImm(RV_T0, RV_T0, 1)
        } else if compare_code == MirCompareOp.McGt {
            this.encoder.sltRegs(RV_T0, RV_T1, RV_T0)
        } else {
            /* McGe */
            this.encoder.sltRegs(RV_T0, RV_T0, RV_T1)
            this.encoder.xoriImm(RV_T0, RV_T0, 1)
        }
        this.storeReg(instr.dest, RV_T0)
    }

    emitCallInstruction(instr: MirInstr) {
        if instr.symbol == "__builtin_print" || instr.symbol == "__builtin_println" {
            this.emitBuiltinPrint(instr)
            return
        }
        if instr.arguments.length > 8 {
            this.backendError("riscv 调用实参超过 8 个暂不支持：" + instr.symbol)
            return
        }
        var index = 0
        while index < instr.arguments.length {
            this.loadReg(RV_A0 + index, instr.arguments[index])
            index += 1
        }
        this.emitCall(instr.symbol)
        if instr.dest >= 0 {
            this.storeReg(instr.dest, RV_A0)
        }
    }

    /* 内建输出：逐个字符串 puts，空格分隔；println 末尾补换行。
     * 字符串在 MIR 里就是 C 字符串指针（ConstString 生成的 .rodata 标签）。 */
    emitBuiltinPrint(instr: MirInstr) {
        var index = 0
        while index < instr.arguments.length {
            if index > 0 {
                this.encoder.addiImm(RV_A0, RV_ZERO, 32)
                this.emitCall("putchar")
            }
            this.loadReg(RV_A0, instr.arguments[index])
            this.emitCall("puts")
            index += 1
        }
        if instr.symbol == "__builtin_println" {
            this.encoder.addiImm(RV_A0, RV_ZERO, 10)
            this.emitCall("putchar")
        }
        if instr.dest >= 0 {
            this.encoder.addiImm(RV_A0, RV_ZERO, 0)
            this.storeReg(instr.dest, RV_A0)
        }
    }

    /* ---------------------------------------------------------------- 数据 */

    /* 字符串常量进 .rodata：同内容去重，末尾补 0（C 字符串）。 */
    internString(text: string): string {
        if this.stringCache.has(text) {
            return this.stringCache[text]
        }
        this.dataCounter += 1
        var label = ".Lstr_" + (string)this.dataCounter
        this.dataEmitter.bindLabel(label)
        var index = 0
        while index < text.length {
            this.dataEmitter.emitByte(text.charCodeAt(index) & 255)
            index += 1
        }
        this.dataEmitter.emitByte(0)
        this.stringCache.set(text, label)
        return label
    }

    /* ---------------------------------------------------------------- 落盘 */

    writeObject(path: string): bool {
        var writer = new RiscvElfWriter(this)
        return writer.writeObject(path)
    }

    /* 写出 ELF64 静态可执行文件（Linux RISC-V 64，单 PT_LOAD） */
    writeExecutable(path: string): bool {
        var writer = new RiscvExecWriter(this)
        return writer.write(path)
    }

    /* 入口桩由可执行文件写出器单独构造（放在 .text 之前），这里不需要发射。 */
    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int {
        return 0
    }

    resolveLocalLabels() {
        this.resolveBranchFixups()
    }
}

// ============================================================================
// ELF64 可重定位目标文件写出
//
// 节布局（与 RVS_* 常量一致）：
//   0 NULL | 1 .text | 2 .rela.text | 3 .rodata | 4 .symtab | 5 .strtab | 6 .shstrtab
//
// 符号表按 ELF 约定排序：全部 STB_LOCAL 在前，STB_GLOBAL 在后，
// sh_info 记录第一个全局符号的下标；未定义的外部导入 shndx = 0。
// ============================================================================

export class RiscvElfWriter {
    var code: RiscvCodeGenerator

    init(code: RiscvCodeGenerator) {
        this.code = code
    }

    writeObject(path: string): bool {
        /* ---------------- 符号表收集 ---------------- */
        var local_names: Vector<string> = []
        var local_sections: Vector<int> = []
        var local_values: Vector<int> = []
        var local_types: Vector<int> = []
        var global_names: Vector<string> = []
        var global_sections: Vector<int> = []
        var global_values: Vector<int> = []
        var global_types: Vector<int> = []
        var index_of: Map<string, int> = new Map<string, int>()

        /* 1) .text 内的局部辅助标签（%pcrel_lo12 的目标）
         * 注意：ELF 要求符号表 0 号是 NULL 符号，所以真实符号从下标 1 开始。 */
        for name in this.code.localSymbolOrder {
            index_of.set(name, 1 + local_names.length)
            local_names.push(name)
            local_sections.push(RVS_TEXT)
            local_values.push(this.code.localSymbols[name])
            local_types.push(0)
        }
        /* 2) .rodata 字符串标签 */
        for label_name in this.code.dataEmitter.labels.keys() {
            if index_of.has(label_name) {
                continue
            }
            index_of.set(label_name, 1 + local_names.length)
            local_names.push(label_name)
            local_sections.push(RVS_RODATA)
            local_values.push(this.code.dataEmitter.labelOffset(label_name))
            local_types.push(1)
        }
        var local_count = local_names.length
        /* 3) 函数符号（全局） */
        for function_name in this.code.functionOffsets.keys() {
            if index_of.has(function_name) {
                continue
            }
            index_of.set(function_name, 1 + local_count + global_names.length)
            global_names.push(function_name)
            global_sections.push(RVS_TEXT)
            global_values.push(this.code.functionOffsets[function_name])
            global_types.push(2)
        }
        /* 4) 外部导入（未定义符号） */
        for relocation in this.code.relocations {
            if index_of.has(relocation.symbol) {
                continue
            }
            index_of.set(relocation.symbol, 1 + local_count + global_names.length)
            global_names.push(relocation.symbol)
            global_sections.push(0)
            global_values.push(0)
            global_types.push(0)
        }
        var symbol_count = local_count + global_names.length

        /* ---------------- 字符串表 ---------------- */
        var strtab = new PeBuffer()
        strtab.writeU8(0)
        var name_offsets: Vector<int> = []
        var local_index = 0
        while local_index < local_count {
            name_offsets.push(strtab.size())
            strtab.writeAsciiZ(local_names[local_index])
            local_index += 1
        }
        while local_index < symbol_count {
            name_offsets.push(strtab.size())
            strtab.writeAsciiZ(global_names[local_index - local_count])
            local_index += 1
        }

        /* ---------------- 节名字符串表 ---------------- */
        var section_names: Vector<string> = [".text", ".rela.text", ".rodata",
                                            ".symtab", ".strtab", ".shstrtab"]
        var shstrtab = new PeBuffer()
        shstrtab.writeU8(0)
        var section_name_offsets: Vector<int> = []
        for section_name in section_names {
            section_name_offsets.push(shstrtab.size())
            shstrtab.writeAsciiZ(section_name)
        }

        /* ---------------- 文件布局 ---------------- */
        var text_size = this.code.emitter.length()
        var rela_size = this.code.relocations.length * 24
        var rodata_size = this.code.dataEmitter.length()
        /* 符号表：NULL 符号（24 字节全 0）+ 局部符号 + 全局符号 */
        var symtab_size = (symbol_count + 1) * 24
        var text_offset = 64
        var rela_offset = align_up(text_offset + text_size, 8)
        var rodata_offset = align_up(rela_offset + rela_size, 8)
        var symtab_offset = align_up(rodata_offset + rodata_size, 8)
        var strtab_offset = symtab_offset + symtab_size
        var shstrtab_offset = strtab_offset + strtab.size()
        var section_header_offset = align_up(shstrtab_offset + shstrtab.size(), 8)
        var section_count = 7

        /* ---------------- ELF64 头 ---------------- */
        var out = new PeBuffer()
        out.writeU8(0x7F)
        out.writeAscii("ELF")
        out.writeU8(2)                  /* EI_CLASS：64 位 */
        out.writeU8(1)                  /* EI_DATA：小端 */
        out.writeU8(1)                  /* EI_VERSION */
        out.writeU8(0)                  /* EI_OSABI：System V */
        out.writeU8(0)                  /* EI_ABIVERSION */
        out.writeZeros(7)
        out.writeU16(1)                 /* e_type：ET_REL（可重定位） */
        out.writeU16(243)               /* e_machine：EM_RISCV */
        out.writeU32(1)                 /* e_version */
        out.writeU64(0)                 /* e_entry */
        out.writeU64(0)                 /* e_phoff */
        out.writeU64(section_header_offset)
        out.writeU32(0)                 /* e_flags：不带 RVC、软浮点 ABI */
        out.writeU16(64)                /* e_ehsize */
        out.writeU16(0)                 /* e_phentsize */
        out.writeU16(0)                 /* e_phnum */
        out.writeU16(64)                /* e_shentsize */
        out.writeU16(section_count)
        out.writeU16(RVS_SHSTRTAB)      /* e_shstrndx */

        /* ---------------- 节数据 ---------------- */
        out.fillTo(text_offset)
        out.writeBytesSequence(this.code.emitter.bytes())

        out.fillTo(rela_offset)
        for relocation in this.code.relocations {
            var symbol_index = index_of[relocation.symbol]
            out.writeU64(relocation.offset)
            out.writeU64((symbol_index << 32) | (relocation.kind & 0xFFFFFFFF))
            out.writeU64(relocation.addend)
        }

        out.fillTo(rodata_offset)
        out.writeBytesSequence(this.code.dataEmitter.bytes())

        out.fillTo(symtab_offset)
        /* 0 号 NULL 符号 */
        write_elf_symbol(out, 0, 0, 0, 0, 0)
        var symbol_cursor = 0
        while symbol_cursor < local_count {
            write_elf_symbol(out, name_offsets[symbol_cursor], 0, local_types[symbol_cursor],
                             local_sections[symbol_cursor], local_values[symbol_cursor])
            symbol_cursor += 1
        }
        while symbol_cursor < symbol_count {
            var global_index = symbol_cursor - local_count
            write_elf_symbol(out, name_offsets[symbol_cursor], 1, global_types[global_index],
                             global_sections[global_index], global_values[global_index])
            symbol_cursor += 1
        }

        out.fillTo(strtab_offset)
        out.writeBytesSequence(strtab.data.bytes())

        out.fillTo(shstrtab_offset)
        out.writeBytesSequence(shstrtab.data.bytes())

        /* ---------------- 节表 ---------------- */
        out.fillTo(section_header_offset)
        write_elf_section(out, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        write_elf_section(out, section_name_offsets[0], 1, 0x6, text_offset, text_size,
                          0, 0, 4, 0)
        write_elf_section(out, section_name_offsets[1], 4, 0, rela_offset, rela_size,
                          RVS_SYMTAB, RVS_TEXT, 8, 24)
        write_elf_section(out, section_name_offsets[2], 1, 0x2, rodata_offset, rodata_size,
                          0, 0, 8, 0)
        write_elf_section(out, section_name_offsets[3], 2, 0, symtab_offset, symtab_size,
                          RVS_STRTAB, local_count + 1, 8, 24)
        write_elf_section(out, section_name_offsets[4], 3, 0, strtab_offset, strtab.size(),
                          0, 0, 1, 0)
        write_elf_section(out, section_name_offsets[5], 3, 0, shstrtab_offset, shstrtab.size(),
                          0, 0, 1, 0)

        fs.write_bytes(path, out.data)
        return true
    }
}

/* 一个 24 字节的 ELF64 符号表项 */
export function write_elf_symbol(out: PeBuffer, name_offset: int, bind: int, symbol_type: int,
                          section_index: int, value: int) {
    out.writeU32(name_offset)
    out.writeU8(((bind & 15) << 4) | (symbol_type & 15))
    out.writeU8(0)
    out.writeU16(section_index)
    out.writeU64(value)
    out.writeU64(0)
}

/* 一个 64 字节的 ELF64 节表项（可重定位目标文件不填 sh_addr） */
export function write_elf_section(out: PeBuffer, name_offset: int, section_type: int, flags: int,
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

// ============================================================================
// ELF64 静态可执行文件写出（Linux RISC-V 64）
//
// 与目标文件写出器共用同一份 .text / .rodata 与重定位记录，差别只在容器：
//   * e_type 换成 ET_EXEC、单 PT_LOAD（R+W+X，基址 0x10000），无节表；
//   * 重定位不落盘成 .rela.text，而是在写盘前按固定基址算成立即数写死；
//   * .text 前多一段 _start 桩，e_entry 指向桩首：
//         jal ra, main      （偏移在布局确定后回填）
//         li a7, 93         （exit 系统调用号）
//         ecall
//
// 文件内布局（顺序即偏移顺序）：
//   ELF 头(64) + 程序头(56) + 对齐填充 + _start 桩(16) + .text + .rodata + .data
//
// 限制：不解析外部导入（puts / calloc 等没有实现），因此引用 libc 的程序
//       仍需 --emit=obj 交给系统链接器。
// ============================================================================

export class RiscvExecWriter {
    var code: RiscvCodeGenerator
    /* 加载基址：单段映像固定放 0x10000，避开内核保留的低地址页 */
    var imageBase: int = 0x10000

    init(code: RiscvCodeGenerator) {
        this.code = code
    }

    /* 生成可执行文件；成功返回 true。 */
    write(path: string): bool {
        /* 1) .data 段的全局变量：按符号顺序每个 8 字节，初值取 codegen 的初值表 */
        var global_names: Vector<string> = []
        for global_name in this.code.globalInitials.keys() {
            global_names.push(global_name)
        }
        var data_size = global_names.length * 8

        /* 2) 段布局：入口桩紧跟在程序头之后，.text 紧跟桩 */
        var start_offset = align_up(64 + 56, 16)
        var start_size = 16
        var text_offset = start_offset + start_size
        var text_size = this.code.emitter.length()
        var rodata_offset = text_offset + text_size
        var rodata_size = this.code.dataEmitter.length()
        var data_offset = rodata_offset + rodata_size
        var file_size = data_offset + data_size
        var memory_size = align_up(file_size, 0x1000)

        /* 3) 入口函数必须先被生成过 */
        var main_name = this.findMainSymbol()
        if main_name.length == 0 {
            this.fail("riscv 可执行文件找不到入口函数 main")
            return false
        }

        /* 4) 把 .text 内的重定位算成绝对地址写死（固定基址，不再需要重定位表） */
        if !this.applyRelocations(text_offset, rodata_offset) {
            return false
        }

        /* 5) _start 桩的指令（写在文件里的位置由 start_offset 决定）：
         *      jal ra, main / li a7, 93 / ecall */
        var main_address = this.imageBase + text_offset + this.code.functionOffsets[main_name]
        /* jal 的偏移相对"本条指令地址"，桩首就是本条指令 */
        var jump_delta = main_address - (this.imageBase + start_offset)
        var jump_word = this.code.encoder.encodeJ(jump_delta, RV_RA)
        /* li a7, 93 → addi a7, zero, 93（exit 的系统调用号） */
        var exit_word = this.code.encoder.encodeI(93, RV_ZERO, RV_F3_ADD_SUB, RV_A7, RV_OP_IMM)

        /* 6) 写文件：ELF 头 + 程序头 + 桩 + 各段 */
        var out = new PeBuffer()
        out.writeU8(0x7F)
        out.writeAscii("ELF")
        out.writeU8(2)                  /* EI_CLASS：64 位 */
        out.writeU8(1)                  /* EI_DATA：小端 */
        out.writeU8(1)                  /* EI_VERSION */
        out.writeU8(0)                  /* EI_OSABI：System V */
        out.writeU8(0)                  /* EI_ABIVERSION */
        out.writeZeros(7)
        out.writeU16(2)                 /* e_type：ET_EXEC（可执行） */
        out.writeU16(243)               /* e_machine：EM_RISCV */
        out.writeU32(1)                 /* e_version */
        out.writeU64(this.imageBase + start_offset)   /* e_entry：指向 _start 桩 */
        out.writeU64(64)                /* e_phoff：程序头紧跟 ELF 头 */
        out.writeU64(0)                 /* e_shoff：无节表 */
        /* e_flags：0 = 无压缩指令、软浮点 ABI（本后端只发 32 位指令） */
        out.writeU32(0)
        out.writeU16(64)                /* e_ehsize */
        out.writeU16(56)                /* e_phentsize */
        out.writeU16(1)                 /* e_phnum：单 PT_LOAD */
        out.writeU16(0)                 /* e_shentsize */
        out.writeU16(0)                 /* e_shnum */
        out.writeU16(0)                 /* e_shstrndx */
        /* 程序头：把整个文件映射成一段可读可写可执行的 PT_LOAD */
        out.writeU32(1)                 /* p_type：PT_LOAD */
        out.writeU32(7)                 /* p_flags：R + W + X */
        out.writeU64(0)                 /* p_offset：从文件 0 开始（含 ELF 头） */
        out.writeU64(this.imageBase)    /* p_vaddr */
        out.writeU64(this.imageBase)    /* p_paddr */
        out.writeU64(file_size)         /* p_filesz */
        out.writeU64(memory_size)       /* p_memsz：按页对齐 */
        out.writeU64(0x1000)            /* p_align */

        out.fillTo(start_offset)
        /* _start 桩：jal ra, main; li a7, 93; ecall; 再补 4 字节对齐填充 */
        out.writeU32(jump_word)
        out.writeU32(exit_word)
        out.writeU32(0x00000073)        /* ecall */
        out.writeZeros(4)
        out.writeBytesSequence(this.code.emitter.bytes())
        out.writeBytesSequence(this.code.dataEmitter.bytes())
        /* .data：没有全局初值表时长度为 0，等价于跳过该段 */
        var data_index = 0
        while data_index < global_names.length {
            out.writeU64(this.code.globalInitials[global_names[data_index]])
            data_index += 1
        }

        fs.write_bytes(path, out.data)
        return true
    }

    /* 入口函数符号：根包 main 即 _YI_F_main；其它包退化为取任一以 main 结尾的函数。 */
    findMainSymbol(): string {
        if this.code.functionOffsets.has("_YI_F_main") {
            return "_YI_F_main"
        }
        for function_name in this.code.functionOffsets.keys() {
            if function_name.endsWith("main") {
                return function_name
            }
        }
        return ""
    }

    /* 符号 → 绝对地址：函数落在 .text，字符串标签落在 .rodata；找不到返回 -1。 */
    symbolAddress(symbol: string, text_offset: int, rodata_offset: int): int {
        if this.code.functionOffsets.has(symbol) {
            return this.imageBase + text_offset + this.code.functionOffsets[symbol]
        }
        var label_offset = this.code.dataEmitter.labelOffset(symbol)
        if label_offset >= 0 {
            return this.imageBase + rodata_offset + label_offset
        }
        return -1
    }

    /* 应用 .text 内的重定位：R_RISCV_CALL / PCREL_HI20 / PCREL_LO12_I。
     * 基址固定，因此相对偏移可以直接算成 auipc 的高 20 位与低位指令的 12 位立即数。 */
    applyRelocations(text_offset: int, rodata_offset: int): bool {
        /* auipc 指令偏移 → 它要指向的目标地址（供配对的 PCREL_LO12_I 复用同一份高位） */
        var high_targets: Map<int, int> = new Map<int, int>()
        for relocation in this.code.relocations {
            var kind = relocation.kind
            if kind == RV_RELOC_CALL {
                var target = this.symbolAddress(relocation.symbol, text_offset, rodata_offset)
                if target < 0 {
                    this.fail("ELF 可执行不支持外部符号 '" + relocation.symbol +
                              "'（请改用 --emit=obj）")
                    return false
                }
                var delta = target - (this.imageBase + text_offset + relocation.offset)
                var high = (delta + 0x800) >> 12
                this.patchAuipc(relocation.offset, high)
                /* auipc 后面一定是 jalr ra, lo(ra) */
                this.patchImm12(relocation.offset + 4, delta - (high << 12))
                continue
            }
            if kind == RV_RELOC_PCREL_HI20 {
                var target = this.symbolAddress(relocation.symbol, text_offset, rodata_offset)
                if target < 0 {
                    this.fail("riscv 后端找不到数据标签 '" + relocation.symbol + "'")
                    return false
                }
                var delta = target - (this.imageBase + text_offset + relocation.offset)
                var high = (delta + 0x800) >> 12
                high_targets.set(relocation.offset, target)
                this.patchAuipc(relocation.offset, high)
                continue
            }
            if kind == RV_RELOC_PCREL_LO12_I {
                if !this.code.localSymbols.has(relocation.symbol) {
                    this.fail("riscv 后端找不到 pcrel_hi 标签：" + relocation.symbol)
                    return false
                }
                var auipc_offset = this.code.localSymbols[relocation.symbol]
                if !high_targets.has(auipc_offset) {
                    this.fail("riscv 后端缺少 pcrel_hi 目标：" + relocation.symbol)
                    return false
                }
                var delta = high_targets[auipc_offset] -
                            (this.imageBase + text_offset + auipc_offset)
                var high = (delta + 0x800) >> 12
                this.patchImm12(relocation.offset, delta - (high << 12))
                continue
            }
            this.fail("riscv 可执行文件遇到不支持的重定位类型：" + (string)kind)
            return false
        }
        return true
    }

    /* 改写 auipc 的 20 位高位立即数（保留 rd 与 opcode 字段） */
    patchAuipc(at: int, high: int) {
        var word = this.code.emitter.buffer.getUint32(at)
        this.code.emitter.patchInt32(at, (word & 0xFFF) | ((high & 0xFFFFF) << 12))
    }

    /* 改写 I 型指令（addi / jalr）的 12 位立即数（保留低 20 位的 funct3/rd/opcode） */
    patchImm12(at: int, low: int) {
        var word = this.code.emitter.buffer.getUint32(at)
        this.code.emitter.patchInt32(at, (word & 0xFFFFF) | ((low & 4095) << 20))
    }

    fail(message: string) {
        this.code.context.bag.error(this.code.context.currentSource, 0, 0, "B0034", message)
    }
}

