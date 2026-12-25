// ============================================================================
// compiler / backend —— arm64（AArch64）代码生成器
//
// 输出：ELF64 可重定位目标文件（AArch64 / LP64，ET_REL）；
//       --platform=linux 时也可直接产出 ELF64 可执行文件（ET_EXEC，单 PT_LOAD）。
// 参考：compiler/backend_arm64.y（旧实现的指令选择）+ compiler/asm_arm64.y
//       （旧实现的编码规则）；本文件把两者合并成"直接发字节"，不再产出汇编文本。
//
// 栈槽模型（第一版，正确优先；与 x64 后端的思路一致）：
//   * 每个虚拟寄存器一个 8 字节栈槽，偏移 -8*(vreg+1)，基址 x29（帧指针）；
//   * 序言：stp x29,x30,[sp,#-16]! / mov x29,sp / sub sp,sp,#frame
//     （frame = align_up(registerCount*8, 16)，保证 bl 时 sp 仍是 16 字节对齐）；
//   * 尾声：mov sp,x29 / ldp x29,x30,[sp],#16 / ret；
//   * 运算统一经 x9/x10 中转，地址计算用 x16（都是调用者保存寄存器，
//     不需要序言保存，也不会与 AAPCS64 的实参/返回寄存器冲突）。
//
// 调用约定 AAPCS64：整数实参 x0-x7，返回值 x0；外部导入（puts/printf/calloc…）
// 只作为 ELF 未定义符号出现，由链接器解析。
//
// 字符串常量：写进 .rodata 的 C 字符串（末尾补 0），取地址用
// adrp + add :lo12:（两条重定位，交给链接器回填页基址与页内低 12 位）。
//
// 编码细节集中在 arm64_encoder.y（Arm64Encoder）；本文件只做指令选择与布局。
// ============================================================================

import "backend" { ByteEmitter, MirCodeGenerator }
import "mir" { MirCompareOp, MirFunction, MirInstr, MirOpcode }
import "semantic" { SemanticContext, align_up }

import "strconv"
import "fs"

/* ELF 节索引（与 writeObject 里的节头顺序严格一致）。
 * 用 enum 而不是顶层 const：旧编译器把带初始化的全局量都展开进同一个全局
 * 初始化函数，全局量多到一定程度会撞上它的临时槽上限。 */
export enum Arm64Section: int {
    Text = 1
    Rodata = 2
}

export class Arm64CodeGenerator implements MirCodeGenerator {
    var context: SemanticContext
    var errors: int
    var textEmitter: ByteEmitter
    var dataEmitter: ByteEmitter
    var encoder: Arm64Encoder
    /* 函数符号 → .text 内偏移 / 函数体字节数（符号表用） */
    var functionOffsets: Map<string, int>
    var functionSizes: Map<string, int>
    /* 字符串常量去重：内容 → .rodata 标签 */
    var stringCache: Map<string, string>
    var stringCounter: int

    init(context: SemanticContext, enable_registers: bool) {
        this.context = context
        this.errors = 0
        this.textEmitter = new ByteEmitter()
        this.dataEmitter = new ByteEmitter()
        this.encoder = new Arm64Encoder(this.textEmitter)
        this.functionOffsets = new Map<string, int>()
        this.functionSizes = new Map<string, int>()
        this.stringCache = new Map<string, string>()
        this.stringCounter = 0
        /* enable_registers 在 arm64 第一版里一律忽略：全部走栈槽。
         * 保留参数是为了让工厂签名与 x86-64/32 位后端保持一致。 */
    }

    errorCount(): int {
        return this.errors
    }

    backendError(message: string) {
        this.errors += 1
        this.context.bag.error(this.context.currentSource, 0, 0, "B0031", message)
    }

    /* ---------------------------------------------------------------- 栈槽 */

    /* vreg → 栈槽偏移（相对 x29，负数） */
    slotOffset(register: int): int {
        return 0 - (8 * (register + 1))
    }

    /* 把 vreg 读进物理寄存器。
     * 栈槽偏移在 [-256,-8] 区间时直接用 LDUR（有符号 9 位偏移）；
     * 更深的槽退化成"先算地址到 x16，再按 0 偏移装载"。 */
    loadTo(register: int, target: int) {
        var offset = this.slotOffset(register)
        if offset >= -256 {
            this.encoder.load64Unscaled(target, Arm64Reg.X29, offset)
            return
        }
        this.slotAddress(register)
        this.encoder.load64(target, Arm64Reg.X16, 0)
    }

    /* 把物理寄存器写回 vreg 的栈槽（策略同 loadTo） */
    storeFrom(register: int, source: int) {
        var offset = this.slotOffset(register)
        if offset >= -256 {
            this.encoder.store64Unscaled(source, Arm64Reg.X29, offset)
            return
        }
        this.slotAddress(register)
        this.encoder.store64(source, Arm64Reg.X16, 0)
    }

    /* 计算 vreg 栈槽地址到 x16（槽特别多时的退路） */
    slotAddress(register: int) {
        var depth = 8 * (register + 1)
        if depth <= 4095 {
            this.encoder.subImm(Arm64Reg.X16, Arm64Reg.X29, depth)
            return
        }
        this.encoder.movRegImm(Arm64Reg.X16, depth)
        this.encoder.subReg(Arm64Reg.X16, Arm64Reg.X29, Arm64Reg.X16)
    }

    /* x16 = base + offset（字段访问用；offset 可为任意 64 位整数） */
    offsetAddress(base: int, offset: int) {
        if offset == 0 {
            this.encoder.movRegReg(Arm64Reg.X16, base)
            return
        }
        if offset > 0 && offset <= 4095 {
            this.encoder.addImm(Arm64Reg.X16, base, offset)
            return
        }
        if offset < 0 && (0 - offset) <= 4095 {
            this.encoder.subImm(Arm64Reg.X16, base, 0 - offset)
            return
        }
        this.encoder.movRegImm(Arm64Reg.X16, offset)
        this.encoder.addReg(Arm64Reg.X16, base, Arm64Reg.X16)
    }

    /* ---------------------------------------------------------------- 帧 */

    /* sub sp, sp, #frame；frame 超过 12 位立即数范围时经 x16 中转 */
    subStack(frame: int) {
        if frame <= 4095 {
            this.encoder.subImm(Arm64Reg.R31, Arm64Reg.R31, frame)
            return
        }
        this.encoder.movRegImm(Arm64Reg.X16, frame)
        this.encoder.subReg(Arm64Reg.R31, Arm64Reg.R31, Arm64Reg.X16)
    }

    emitPrologue(frame: int) {
        this.encoder.pushFrame()
        this.encoder.movFpFromSp()
        if frame > 0 {
            this.subStack(frame)
        }
    }

    emitEpilogue() {
        this.encoder.movSpFromFp()
        this.encoder.popFrame()
        this.encoder.ret()
    }

    /* ---------------------------------------------------------------- 函数 */

    generateFunction(function_node: MirFunction) {
        if function_node.isExtern {
            return
        }
        if this.functionOffsets.has(function_node.symbolName) {
            return
        }
        var start_offset = this.encoder.position()
        this.functionOffsets.set(function_node.symbolName, start_offset)
        var frame = align_up(function_node.registerCount * 8, 16)
        this.emitPrologue(frame)
        /* 形参从 AAPCS64 实参寄存器落进各自的栈槽（第 9 个起在栈上，暂不支持） */
        if function_node.parameters.length > 8 {
            this.backendError("arm64 后端暂不支持超过 8 个形参的函数：" +
                              function_node.symbolName)
        }
        var parameter_index = 0
        while parameter_index < function_node.parameters.length && parameter_index < 8 {
            this.storeFrom(function_node.parameters[parameter_index],
                           arm64_argument_register(parameter_index))
            parameter_index += 1
        }
        for instr in function_node.instructions {
            this.emitInstruction(function_node, instr)
        }
        /* 兜底返回（正常路径已被 MoReturn 覆盖，这里保证函数末尾一定有 ret） */
        this.encoder.movRegImm(Arm64Reg.X0, 0)
        this.emitEpilogue()
        this.functionSizes.set(function_node.symbolName, this.encoder.position() - start_offset)
    }

    /* 函数内标签命名：与 x64 后端保持一致（符号名 + "$" + MIR 标签） */
    labelName(function_node: MirFunction, label: string): string {
        return function_node.symbolName + "$" + label
    }

    /* ---------------------------------------------------------------- 指令 */

    emitInstruction(function_node: MirFunction, instr: MirInstr) {
        var opcode = instr.opcode
        if opcode == MirOpcode.MoNop {
            return
        }
        if opcode == MirOpcode.MoLabel {
            this.encoder.bindLabel(this.labelName(function_node, instr.target))
            return
        }
        if opcode == MirOpcode.MoJump {
            this.encoder.b(this.labelName(function_node, instr.target))
            return
        }
        if opcode == MirOpcode.MoJumpIfZero {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.encoder.cbz(Arm64Reg.X9, this.labelName(function_node, instr.target))
            return
        }
        if opcode == MirOpcode.MoJumpIfNotZero {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.encoder.cbnz(Arm64Reg.X9, this.labelName(function_node, instr.target))
            return
        }
        if opcode == MirOpcode.MoConstInt {
            this.encoder.movRegImm(Arm64Reg.X9, instr.intValue)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoConstFloat {
            /* 第一版把 float64 按位当 64 位整数搬进栈槽（与 x64 后端一致），
             * 浮点运算语义留给后续的浮点寄存器路径 */
            this.encoder.movRegImm(Arm64Reg.X9, strconv.f64_bits(instr.floatValue))
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoConstString {
            var label = this.internString(instr.textValue)
            this.encoder.adrp(Arm64Reg.X9, label)
            this.encoder.addLo12(Arm64Reg.X9, Arm64Reg.X9, label)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoMove {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoAdd {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.addReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoSub {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.subReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoMul {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.mulReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoDiv {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.sdivReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoMod {
            /* 余数：x11 = 商；x9 = 被除数 - 商 * 除数 */
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.sdivReg(Arm64Reg.X11, Arm64Reg.X9, Arm64Reg.X10)
            this.encoder.msubReg(Arm64Reg.X9, Arm64Reg.X11, Arm64Reg.X10, Arm64Reg.X9)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoNeg {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.encoder.negReg(Arm64Reg.X9, Arm64Reg.X9)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoBitAnd {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.andReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoBitOr {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.orrReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoBitXor {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.eorReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoShl {
            this.loadTo(instr.src1, Arm64Reg.X9)
            if instr.src2 >= 0 {
                this.loadTo(instr.src2, Arm64Reg.X10)
            } else {
                /* 强度削弱把移位量折成了立即数（intValue） */
                this.encoder.movRegImm(Arm64Reg.X10, instr.intValue)
            }
            this.encoder.lslReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoShr {
            this.loadTo(instr.src1, Arm64Reg.X9)
            if instr.src2 >= 0 {
                this.loadTo(instr.src2, Arm64Reg.X10)
            } else {
                this.encoder.movRegImm(Arm64Reg.X10, instr.intValue)
            }
            this.encoder.asrReg(Arm64Reg.X9, Arm64Reg.X9, Arm64Reg.X10)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoBitNot {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.encoder.mvnReg(Arm64Reg.X9, Arm64Reg.X9)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoLogicalNot {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.encoder.cmpImm(Arm64Reg.X9, 0)
            this.encoder.csetReg(Arm64Reg.X9, Arm64Cond.Ceq)
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoCompare {
            this.loadTo(instr.src1, Arm64Reg.X9)
            this.loadTo(instr.src2, Arm64Reg.X10)
            this.encoder.cmpReg(Arm64Reg.X9, Arm64Reg.X10)
            this.encoder.csetReg(Arm64Reg.X9, arm64_compare_condition(instr.intValue))
            this.storeFrom(instr.dest, Arm64Reg.X9)
            return
        }
        if opcode == MirOpcode.MoCall {
            this.emitCall(instr)
            return
        }
        if opcode == MirOpcode.MoCallMethod {
            this.emitCall(instr)
            return
        }
        if opcode == MirOpcode.MoNewObject {
            /* calloc(1, size)：零初始化对象块，字段默认值随后由 StoreField 写入 */
            this.encoder.movRegImm(Arm64Reg.X0, 1)
            this.encoder.movRegImm(Arm64Reg.X1, instr.intValue)
            this.encoder.bl("calloc")
            this.storeFrom(instr.dest, Arm64Reg.X0)
            return
        }
        if opcode == MirOpcode.MoLoadField {
            this.emitLoadField(instr)
            return
        }
        if opcode == MirOpcode.MoStoreField {
            this.emitStoreField(instr)
            return
        }
        if opcode == MirOpcode.MoReturn {
            if instr.src1 >= 0 {
                this.loadTo(instr.src1, Arm64Reg.X9)
                this.encoder.movRegReg(Arm64Reg.X0, Arm64Reg.X9)
            } else {
                this.encoder.movRegImm(Arm64Reg.X0, 0)
            }
            this.emitEpilogue()
            return
        }
        this.backendError("arm64 后端尚未实现该 MIR 指令的编码：opcode=" + (string)opcode)
    }

    /* 读对象字段：base.offset */
    emitLoadField(instr: MirInstr) {
        var offset = instr.intValue
        this.loadTo(instr.src1, Arm64Reg.X9)
        if offset >= 0 && offset <= 32760 && offset % 8 == 0 {
            /* 无符号偏移形式（比例 8） */
            this.encoder.load64(Arm64Reg.X10, Arm64Reg.X9, offset)
        } else {
            this.offsetAddress(Arm64Reg.X9, offset)
            this.encoder.load64(Arm64Reg.X10, Arm64Reg.X16, 0)
        }
        this.storeFrom(instr.dest, Arm64Reg.X10)
    }

    /* 写对象字段：base.offset = value */
    emitStoreField(instr: MirInstr) {
        var offset = instr.intValue
        this.loadTo(instr.src1, Arm64Reg.X9)
        this.loadTo(instr.src2, Arm64Reg.X10)
        if offset >= 0 && offset <= 32760 && offset % 8 == 0 {
            this.encoder.store64(Arm64Reg.X10, Arm64Reg.X9, offset)
            return
        }
        /* 基址要先搬到 x16 再算偏移，避免覆盖 x10 里的值 */
        this.offsetAddress(Arm64Reg.X9, offset)
        this.encoder.store64(Arm64Reg.X10, Arm64Reg.X16, 0)
    }

    /* ---------------------------------------------------------------- 调用 */

    emitCall(instr: MirInstr) {
        if instr.symbol == "__builtin_print" || instr.symbol == "__builtin_println" {
            this.emitBuiltinPrint(instr)
            return
        }
        if instr.arguments.length > 8 {
            this.backendError("arm64 后端调用实参超过 8 个暂不支持（AAPCS64 栈传参未实现）：" +
                              instr.symbol)
            return
        }
        var index = 0
        while index < instr.arguments.length {
            /* 实参寄存器就是 x0..x7；loadTo 只用 x9/x16 中转，不会踩到已就位的实参 */
            this.loadTo(instr.arguments[index], arm64_argument_register(index))
            index += 1
        }
        /* 内部函数与外部导入统一按符号调用：链接器用 R_AARCH64_CALL26 解析，
         * 未定义的（puts/printf/calloc…）就是 ELF 的未定义符号。 */
        this.encoder.bl(instr.symbol)
        if instr.dest >= 0 {
            this.storeFrom(instr.dest, Arm64Reg.X0)
        }
    }

    /* 内建输出：逐个字符串 puts，空格分隔；println 末尾补换行。
     * 字符串在 MIR 里就是 C 字符串指针（ConstString 生成 .rodata 标签）。 */
    emitBuiltinPrint(instr: MirInstr) {
        var index = 0
        while index < instr.arguments.length {
            if index > 0 {
                this.encoder.movRegImm(Arm64Reg.X0, 32)
                this.encoder.bl("putchar")
            }
            this.loadTo(instr.arguments[index], Arm64Reg.X0)
            this.encoder.bl("puts")
            index += 1
        }
        if instr.symbol == "__builtin_println" {
            this.encoder.movRegImm(Arm64Reg.X0, 10)
            this.encoder.bl("putchar")
        }
        if instr.dest >= 0 {
            this.encoder.movRegImm(Arm64Reg.X0, 0)
            this.storeFrom(instr.dest, Arm64Reg.X0)
        }
    }

    /* ---------------------------------------------------------------- 数据 */

    /* 字符串常量进 .rodata：同内容去重，返回数据标签 */
    internString(text: string): string {
        if this.stringCache.has(text) {
            return this.stringCache[text]
        }
        this.stringCounter += 1
        var label = "str_" + (string)this.stringCounter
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

    /* 目标文件阶段不需要入口桩：_start / main 的包装由链接器或 C 运行时提供，
     * 因此这里只占位返回 0（驱动不依赖返回值做布局）。 */
    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int {
        return 0
    }

    resolveLocalLabels() {
        var missing = this.encoder.resolveLabels()
        if missing > 0 {
            this.backendError("arm64 后端有 " + (string)missing + " 个跳转目标标签未定义")
        }
    }

    /* ---------------------------------------------------------------- 落盘 */

    writeObject(path: string): bool {
        var writer = new Arm64ElfWriter(this)
        return writer.writeObject(path)
    }

    /* 写出 ELF64 可执行文件（Linux / AArch64，静态、固定基址）。
     * 布局、_start 桩与重定位应用都在 Arm64ExecWriter 里，这里只做转发。 */
    writeExecutable(path: string): bool {
        var writer = new Arm64ExecWriter(this)
        return writer.write(path)
    }
}

/* MIR 比较码 → AArch64 条件码（有符号比较） */
export function arm64_compare_condition(compare_code: int): int {
    if compare_code == MirCompareOp.McEq {
        return Arm64Cond.Ceq
    }
    if compare_code == MirCompareOp.McNe {
        return Arm64Cond.Cne
    }
    if compare_code == MirCompareOp.McLt {
        return Arm64Cond.Clt
    }
    if compare_code == MirCompareOp.McLe {
        return Arm64Cond.Cle
    }
    if compare_code == MirCompareOp.McGt {
        return Arm64Cond.Cgt
    }
    if compare_code == MirCompareOp.McGe {
        return Arm64Cond.Cge
    }
    return Arm64Cond.Ceq
}

/* AAPCS64 前 8 个整数实参寄存器就是 x0-x7，编号与位置一致 */
export function arm64_argument_register(index: int): int {
    if index < 8 {
        return index
    }
    return Arm64Reg.X7
}

// ============================================================================
// ELF64 可重定位目标文件写出（AArch64）
//
// 节布局（7 个节头，索引固定）：
//   0             空节（ELF 规定）
//   1 .text       PROGBITS  ALLOC|EXECINSTR   代码
//   2 .rodata     PROGBITS  ALLOC             字符串常量
//   3 .rela.text  RELA      link=.symtab info=.text
//   4 .symtab     SYMTAB    link=.strtab  info=第一个全局符号下标
//   5 .strtab     STRTAB
//   6 .shstrtab   STRTAB
//
// 重定位只有三类：CALL26（bl）、ADR_PREL_PG_HI21 + ADD_ABS_LO12_NC（取数据地址）。
// 函数内标签的分支已经在 Arm64Encoder 里回填成相对位移，不产生重定位。
// 加数一律 0：每个数据标签、每个函数符号本身就是重定位目标。
// ============================================================================

export class Arm64ElfWriter {
    var code: Arm64CodeGenerator
    /* 符号表（下标即 ELF 符号索引）：名称/所在节/值/大小/绑定/类型 */
    var symbolNames: Vector<string>
    var symbolSections: Vector<int>
    var symbolValues: Vector<int>
    var symbolSizes: Vector<int>
    var symbolBinds: Vector<int>
    var symbolKinds: Vector<int>
    var symbolIndex: Map<string, int>
    /* 局部符号个数（含索引 0 的空符号）：写进 .symtab 的 sh_info */
    var localCount: int

    init(code: Arm64CodeGenerator) {
        this.code = code
        this.symbolNames = []
        this.symbolSections = []
        this.symbolValues = []
        this.symbolSizes = []
        this.symbolBinds = []
        this.symbolKinds = []
        this.symbolIndex = new Map<string, int>()
        /* 索引 0 必须是空符号（st_name=0, st_info=0, st_shndx=0） */
        this.symbolNames.push("")
        this.symbolSections.push(0)
        this.symbolValues.push(0)
        this.symbolSizes.push(0)
        this.symbolBinds.push(0)
        this.symbolKinds.push(0)
        this.localCount = 1
    }

    /* 追加一个符号：section 0 表示未定义（外部导入） */
    addSymbol(name: string, section: int, value: int, size: int, bind: int, kind: int) {
        if name.length > 0 {
            if this.symbolIndex.has(name) {
                return
            }
            this.symbolIndex.set(name, this.symbolNames.length)
        }
        this.symbolNames.push(name)
        this.symbolSections.push(section)
        this.symbolValues.push(value)
        this.symbolSizes.push(size)
        this.symbolBinds.push(bind)
        this.symbolKinds.push(kind)
    }

    functionSize(name: string): int {
        if this.code.functionSizes.has(name) {
            return this.code.functionSizes[name]
        }
        return 0
    }

    /* 填零到绝对文件偏移：各节的文件偏移必须与节头声明严格一致 */
    fillTo(out: Buffer, target: int) {
        while out.length() < target {
            out.writeUint8(0)
        }
    }

    writeObject(path: string): bool {
        /* ---------------- 1) 符号表：局部在前，全局/未定义在后 ---------------- */
        for label_name in this.code.dataEmitter.labels.keys() {
            this.addSymbol(label_name, Arm64Section.Rodata,
                           this.code.dataEmitter.labelOffset(label_name), 0, 0, 1)
        }
        this.localCount = this.symbolNames.length
        for function_name in this.code.functionOffsets.keys() {
            this.addSymbol(function_name, Arm64Section.Text,
                           this.code.functionOffsets[function_name],
                           this.functionSize(function_name), 1, 2)
        }
        for reloc in this.code.encoder.relocations {
            if !this.symbolIndex.has(reloc.name) {
                /* 只被引用、本单元未定义：puts / printf / calloc 之类的外部符号 */
                this.addSymbol(reloc.name, 0, 0, 0, 1, 0)
            }
        }
        /* ---------------- 2) 重定位表 ---------------- */
        var reloc_offsets: Vector<int> = []
        var reloc_kinds: Vector<int> = []
        var reloc_symbols: Vector<int> = []
        for reloc in this.code.encoder.relocations {
            if !this.symbolIndex.has(reloc.name) {
                this.code.backendError("目标文件缺少重定位目标符号 '" + reloc.name + "'")
                return false
            }
            reloc_offsets.push(reloc.offset)
            reloc_kinds.push(reloc.kind)
            reloc_symbols.push(this.symbolIndex[reloc.name])
        }
        /* ---------------- 3) 字符串表 ---------------- */
        var strtab = new Buffer()
        strtab.writeUint8(0)
        var name_offsets: Vector<int> = []
        for name in this.symbolNames {
            if name.length == 0 {
                name_offsets.push(0)
                continue
            }
            name_offsets.push(strtab.length())
            var name_index = 0
            while name_index < name.length {
                strtab.writeUint8(name.charCodeAt(name_index))
                name_index += 1
            }
            strtab.writeUint8(0)
        }
        /* ---------------- 4) 节头名称表 ---------------- */
        var shstrtab = new Buffer()
        shstrtab.writeUint8(0)
        var sh_text = append_section_name(shstrtab, ".text")
        var sh_rodata = append_section_name(shstrtab, ".rodata")
        var sh_rela = append_section_name(shstrtab, ".rela.text")
        var sh_symtab = append_section_name(shstrtab, ".symtab")
        var sh_strtab = append_section_name(shstrtab, ".strtab")
        var sh_shstrtab = append_section_name(shstrtab, ".shstrtab")
        /* ---------------- 5) 各节文件偏移 ---------------- */
        var text_size = this.code.textEmitter.length()
        var rodata_size = this.code.dataEmitter.length()
        var rela_size = reloc_offsets.length * 24
        var symtab_size = this.symbolNames.length * 24
        var text_offset = 64                                  /* ELF64 头正好 64 字节 */
        var rodata_offset = align_up(text_offset + text_size, 8)
        var rela_offset = align_up(rodata_offset + rodata_size, 8)
        var symtab_offset = align_up(rela_offset + rela_size, 8)
        var strtab_offset = symtab_offset + symtab_size
        var shstrtab_offset = strtab_offset + strtab.length()
        var section_table_offset = align_up(shstrtab_offset + shstrtab.length(), 8)
        /* ---------------- 6) 输入并落盘 ---------------- */
        var out = new Buffer()
        write_elf_header(out, section_table_offset)
        this.fillTo(out, text_offset)
        out.writeBytes(this.code.textEmitter.bytes())
        this.fillTo(out, rodata_offset)
        out.writeBytes(this.code.dataEmitter.bytes())
        /* .rela.text：Elf64_Rela = r_offset(8) + r_info(8) + r_addend(8)；
         * r_info 低 32 位是类型、高 32 位是符号下标（小端所以先写类型） */
        this.fillTo(out, rela_offset)
        var reloc_index = 0
        while reloc_index < reloc_offsets.length {
            out.writeUint64LE(reloc_offsets[reloc_index])
            out.writeUint32LE(reloc_kinds[reloc_index])
            out.writeUint32LE(reloc_symbols[reloc_index])
            out.writeUint64LE(0)
            reloc_index += 1
        }
        /* .symtab：Elf64_Sym = st_name(4) st_info(1) st_other(1) st_shndx(2)
         *              st_value(8) st_size(8) */
        this.fillTo(out, symtab_offset)
        var symbol_position = 0
        while symbol_position < this.symbolNames.length {
            out.writeUint32LE(name_offsets[symbol_position])
            /* st_info = (bind << 4) | type */
            out.writeUint8((this.symbolBinds[symbol_position] << 4) |
                           this.symbolKinds[symbol_position])
            out.writeUint8(0)
            out.writeUint16LE(this.symbolSections[symbol_position])
            out.writeUint64LE(this.symbolValues[symbol_position])
            out.writeUint64LE(this.symbolSizes[symbol_position])
            symbol_position += 1
        }
        this.fillTo(out, strtab_offset)
        out.appendBytes(strtab, 0, strtab.length())
        this.fillTo(out, shstrtab_offset)
        out.appendBytes(shstrtab, 0, shstrtab.length())
        /* ---------------- 7) 节头表 ---------------- */
        this.fillTo(out, section_table_offset)
        /* 0：空节 */
        this.writeSectionHeader(out, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        /* 1：.text */
        this.writeSectionHeader(out, sh_text, 1, 0x6, text_offset, text_size, 0, 0, 4, 0)
        /* 2：.rodata */
        this.writeSectionHeader(out, sh_rodata, 1, 0x2, rodata_offset, rodata_size, 0, 0, 8, 0)
        /* 3：.rela.text（link=4 符号表，info=1 目标节） */
        this.writeSectionHeader(out, sh_rela, 4, 0, rela_offset, rela_size, 4, 1, 8, 24)
        /* 4：.symtab（link=5 字符串表，info=第一个全局符号下标） */
        this.writeSectionHeader(out, sh_symtab, 2, 0, symtab_offset, symtab_size, 5,
                                this.localCount, 8, 24)
        /* 5：.strtab */
        this.writeSectionHeader(out, sh_strtab, 3, 0, strtab_offset, strtab.length(), 0, 0, 1, 0)
        /* 6：.shstrtab */
        this.writeSectionHeader(out, sh_shstrtab, 3, 0, shstrtab_offset, shstrtab.length(),
                                0, 0, 1, 0)
        fs.write_bytes(path, out)
        return true
    }

    writeSectionHeader(out: Buffer, name_offset: int, kind: int, flags: int,
                       offset: int, size: int, link: int, info: int,
                       alignment: int, entry_size: int) {
        out.writeUint32LE(name_offset)
        out.writeUint32LE(kind)
        out.writeUint64LE(flags)
        out.writeUint64LE(0)                 /* sh_addr：可重定位文件恒为 0 */
        out.writeUint64LE(offset)
        out.writeUint64LE(size)
        out.writeUint32LE(link)
        out.writeUint32LE(info)
        out.writeUint64LE(alignment)
        out.writeUint64LE(entry_size)
    }
}

/* ELF64 头（64 字节）：ET_REL / EM_AARCH64 / 小端 / 7 个节头 */
export function write_elf_header(out: Buffer, section_table_offset: int) {
    out.writeUint8(0x7F)
    out.writeUint8(0x45)                 /* 'E' */
    out.writeUint8(0x4C)                 /* 'L' */
    out.writeUint8(0x46)                 /* 'F' */
    out.writeUint8(2)                    /* EI_CLASS = ELFCLASS64 */
    out.writeUint8(1)                    /* EI_DATA  = ELFDATA2LSB */
    out.writeUint8(1)                    /* EI_VERSION = EV_CURRENT */
    out.writeUint8(0)                    /* EI_OSABI = ELFOSABI_SYSV */
    var pad = 0
    while pad < 8 {
        out.writeUint8(0)
        pad += 1
    }
    out.writeUint16LE(1)                 /* e_type = ET_REL */
    out.writeUint16LE(183)               /* e_machine = EM_AARCH64 */
    out.writeUint32LE(1)                 /* e_version */
    out.writeUint64LE(0)                 /* e_entry */
    out.writeUint64LE(0)                 /* e_phoff：目标文件无程序头 */
    out.writeUint64LE(section_table_offset)
    out.writeUint32LE(0)                 /* e_flags */
    out.writeUint16LE(64)                /* e_ehsize */
    out.writeUint16LE(0)                 /* e_phentsize */
    out.writeUint16LE(0)                 /* e_phnum */
    out.writeUint16LE(64)                /* e_shentsize */
    out.writeUint16LE(7)                 /* e_shnum */
    out.writeUint16LE(6)                 /* e_shstrndx = .shstrtab */
}

/* 往节头名称表追加一个名字，返回它在表内的偏移（表首字节固定是 0） */
export function append_section_name(table: Buffer, text: string): int {
    var at = table.length()
    var index = 0
    while index < text.length {
        table.writeUint8(text.charCodeAt(index))
        index += 1
    }
    table.writeUint8(0)
    return at
}

// ============================================================================
// ELF64 可执行文件写出（Linux / AArch64，静态、固定基址）
//
// 布局（单 PT_LOAD，R＋W＋X，基址 0x400000；p_offset = 0 让 ELF 头也落进该段）：
//     0     ELF64 头（64 字节）
//    64     程序头（56 字节）
//   128     _start 桩（16 对齐，实际 12 字节：bl main / mov x8,#93 / svc #0）
//   140     .text（函数体，函数内分支已在 resolveLabels 阶段回填）
//   ...      .rodata（字符串常量）
//   ...      .data（全局变量，每个 8 字节；本后端暂无全局初值表，长度为 0）
//
// 与目标文件写出的关键差别：镜像地址在写盘时已经完全确定，因此不再输出
// .rela.text 重定位表，而是把 Arm64Encoder 登记的三类重定位直接算成最终指令字：
//   * R_AARCH64_CALL26              bl 函数  → imm26 = (目标 - 指令) / 4
//   * R_AARCH64_ADR_PREL_PG_HI21    取数据地址的高 21 位页差
//   * R_AARCH64_ADD_ABS_LO12_NC     取数据地址的页内低 12 位
// 外部导入（puts / printf / calloc…）在静态单段镜像里无处解析，遇到即报错，
// 需要 libc 的程序仍应走 --emit=obj 交给系统链接器。
// ============================================================================

export class Arm64ExecWriter {
    var code: Arm64CodeGenerator
    /* 镜像基址：与 x64 的 Elf64ExecWriter 保持一致（避开低 64KB 保护页） */
    var imageBase: int = 0x400000

    init(code: Arm64CodeGenerator) {
        this.code = code
    }

    /* 生成可执行文件；成功返回 true。 */
    write(path: string): bool {
        if this.code.context.target.platform != "linux" {
            this.fail("arm64 可执行文件只支持 linux 目标（当前平台 " +
                      this.code.context.target.platform + "）")
            return false
        }
        if !this.code.functionOffsets.has("_YI_F_main") {
            this.fail("找不到入口函数 _YI_F_main")
            return false
        }
        /* 1) 段布局：头部 64 + 程序头 56 之后按 16 字节对齐放 _start 桩 */
        var stub_offset = align_up(64 + 56, 16)
        var text_offset = stub_offset + 12
        var text_size = this.code.textEmitter.length()
        var rodata_offset = text_offset + text_size
        var rodata_size = this.code.dataEmitter.length()
        var data_offset = rodata_offset + rodata_size
        /* arm64 后端还没有全局初值表（MoLoadGlobal / MoStoreGlobal 未实现），
         * 因此 .data 长度为 0；将来接入初值表时只需在这里取 "全局个数 * 8"。 */
        var data_size = 0
        var file_size = data_offset + data_size
        var image_size = align_up(file_size, 0x1000)
        var entry = this.imageBase + stub_offset
        /* 2) 重定位：固定基址，直接算绝对/相对地址后写死指令字 */
        if !this.patchRelocations(text_offset, rodata_offset) {
            return false
        }
        /* 3) 落盘 */
        var out = new Buffer()
        write_arm64_exec_header(out, entry, file_size, image_size)
        this.fillTo(out, stub_offset)
        var stub = this.stubBytes(entry, text_offset)
        out.writeBytes(stub.bytes())
        out.writeBytes(this.code.textEmitter.bytes())
        this.fillTo(out, rodata_offset)
        out.writeBytes(this.code.dataEmitter.bytes())
        this.fillTo(out, data_offset)
        /* .data：每个全局变量 8 字节，初值 0（初值表接入前恒为空） */
        var data_index = 0
        while data_index < data_size {
            out.writeUint64LE(0)
            data_index += 8
        }
        fs.write_bytes(path, out)
        return true
    }

    /* _start 桩：bl main; mov x8,#93（exit64 系统调用号）; svc #0。
     * main 的返回值留在 x0，正好充当 exit 的状态码，不需要额外搬运。 */
    stubBytes(entry: int, text_offset: int): Buffer {
        var stub = new Buffer()
        var main_address = this.imageBase + text_offset +
                           this.code.functionOffsets["_YI_F_main"]
        /* bl 的 imm26：以指令为单位的相对位移（回填目标 = main 函数体） */
        var delta = (main_address - entry) / 4
        stub.writeUint32LE(0x94000000 | (delta & 0x3FFFFFF))
        /* MOVZ X8, #93 */
        stub.writeUint32LE(0xD2800000 | (93 << 5) | Arm64Reg.X8)
        /* SVC #0 */
        stub.writeUint32LE(0xD4000001)
        return stub
    }

    /* 把 encoder 登记的重定位改写成最终指令字；成功返回 true。
     * 所有偏移都是 .text 内偏移，需要加上 text_offset 与基址才是镜像地址。 */
    patchRelocations(text_offset: int, rodata_offset: int): bool {
        for reloc in this.code.encoder.relocations {
            var insn_address = this.imageBase + text_offset + reloc.offset
            if reloc.kind == Arm64RelocKind.Rcall26 {
                if !this.code.functionOffsets.has(reloc.name) {
                    this.fail("可执行文件无法解析外部符号 '" + reloc.name +
                              "'（静态镜像无 libc，请改用 --emit=obj）")
                    return false
                }
                var target = this.imageBase + text_offset +
                             this.code.functionOffsets[reloc.name]
                var delta = (target - insn_address) / 4
                this.code.textEmitter.patchInt32(reloc.offset,
                                                 0x94000000 | (delta & 0x3FFFFFF))
                continue
            }
            var target_address = this.dataAddress(reloc.name, rodata_offset)
            if target_address < 0 {
                this.fail("未定义的数据标签 '" + reloc.name + "'")
                return false
            }
            /* 原指令字用来保留 Rd / Rn（adrp 与 add 的寄存器编号） */
            var word = this.code.textEmitter.buffer.getUint32(reloc.offset)
            if reloc.kind == Arm64RelocKind.RpageHi21 {
                /* ADRP：Xd = (PC 所在页) + imm21 * 4096，
                 * imm21 = 目标页 - 指令页；immlo 占位 30-29，immhi 占位 23-5。
                 * 先裁成 21 位补码再拆分，避免对负数做位右移时的语义差异。 */
                var page_delta = (target_address >> 12) - (insn_address >> 12)
                var imm21 = page_delta & 0x1FFFFF
                var immlo = imm21 & 3
                var immhi = (imm21 >> 2) & 0x7FFFF
                this.code.textEmitter.patchInt32(reloc.offset,
                                                 0x90000000 | (immlo << 29) |
                                                 (immhi << 5) | (word & 31))
                continue
            }
            /* ADD :lo12: —— 页内偏移进 imm12，Rd/Rn 沿用原指令字（位 0-9） */
            this.code.textEmitter.patchInt32(reloc.offset,
                                             0x91000000 |
                                             ((target_address & 0xFFF) << 10) |
                                             (word & 0x3FF))
        }
        return true
    }

    /* 数据符号的镜像地址：字符串标签在 .rodata 里；找不到返回 -1。
     * 全局变量（.data）在本后端尚未接入，故这里只查字符串表。 */
    dataAddress(name: string, rodata_offset: int): int {
        var label_offset = this.code.dataEmitter.labelOffset(name)
        if label_offset < 0 {
            return -1
        }
        return this.imageBase + rodata_offset + label_offset
    }

    /* 填零到绝对文件偏移：段内容必须与程序头声明的大小严格一致 */
    fillTo(out: Buffer, target: int) {
        while out.length() < target {
            out.writeUint8(0)
        }
    }

    fail(message: string) {
        this.code.context.bag.error(this.code.context.currentSource, 0, 0, "B0035", message)
    }
}

/* ELF64 可执行头（64 字节）+ 单 PT_LOAD 程序头（56 字节）。 */
export function write_arm64_exec_header(out: Buffer, entry: int, file_size: int,
                                 image_size: int) {
    out.writeUint8(0x7F)
    out.writeUint8(0x45)                 /* 'E' */
    out.writeUint8(0x4C)                 /* 'L' */
    out.writeUint8(0x46)                 /* 'F' */
    out.writeUint8(2)                    /* EI_CLASS = ELFCLASS64 */
    out.writeUint8(1)                    /* EI_DATA  = ELFDATA2LSB */
    out.writeUint8(1)                    /* EI_VERSION = EV_CURRENT */
    out.writeUint8(0)                    /* EI_OSABI = ELFOSABI_SYSV */
    var pad = 0
    while pad < 8 {
        out.writeUint8(0)
        pad += 1
    }
    out.writeUint16LE(2)                 /* e_type = ET_EXEC */
    out.writeUint16LE(183)               /* e_machine = EM_AARCH64 */
    out.writeUint32LE(1)                 /* e_version */
    out.writeUint64LE(entry)             /* e_entry = _start 桩地址 */
    out.writeUint64LE(64)                /* e_phoff：程序头紧跟 ELF 头 */
    out.writeUint64LE(0)                 /* e_shoff：可执行文件不带节表 */
    out.writeUint32LE(0)                 /* e_flags */
    out.writeUint16LE(64)                /* e_ehsize */
    out.writeUint16LE(56)                /* e_phentsize */
    out.writeUint16LE(1)                 /* e_phnum：只有一个 PT_LOAD */
    out.writeUint16LE(0)                 /* e_shentsize */
    out.writeUint16LE(0)                 /* e_shnum */
    out.writeUint16LE(0)                 /* e_shstrndx */
    /* PT_LOAD：p_offset = 0 / p_vaddr = 基址，整个文件被同一段映射（R＋W＋X） */
    out.writeUint32LE(1)                 /* p_type = PT_LOAD */
    out.writeUint32LE(7)                 /* p_flags = PF_R | PF_W | PF_X */
    out.writeUint64LE(0)                 /* p_offset */
    out.writeUint64LE(0x400000)          /* p_vaddr */
    out.writeUint64LE(0x400000)          /* p_paddr */
    out.writeUint64LE(file_size)         /* p_filesz */
    out.writeUint64LE(image_size)        /* p_memsz（按 0x1000 对齐） */
    out.writeUint64LE(0x1000)            /* p_align */
}
