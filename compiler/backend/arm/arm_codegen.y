// ============================================================================
// compiler / backend —— arm（ARMv7-A32）代码生成器
//
// 目标产物：ELF32 可重定位目标文件（ET_REL / EM_ARM / EABI5），
//           以及 ELF32 静态可执行文件（ET_EXEC，单 PT_LOAD，基址 0x10000，
//           由 ArmElfExecWriter 写出，见文件末尾）。
//
// 第一版模型（正确优先，性能后续提升）：
//   * 每个虚拟寄存器分配一个 4 字节栈槽：[r11 - 4*(vreg+1)]；
//     ARMv7 的字长是 4 字节，所以槽宽取 4，整个帧按 8 字节对齐（AAPCS 要求）；
//   * 帧：push {r11, lr} → mov r11, sp → sub sp, sp, #frame
//     尾声：mov sp, r11 → pop {r11, pc}
//   * 运算统一走 r0/r1 中转；r12(IP) 只用于超范围地址计算，不保存活数据；
//   * 调用遵守 AAPCS32：前 4 个整数实参放 r0-r3，返回值在 r0；
//     被调者可能破坏 r0-r3/r12，所以跨调用存活的值都在栈槽里，天然安全；
//   * 字符串常量写 .rodata（C 字符串，末尾补 0），取地址用 movw/movt 加
//     R_ARM_MOVW_ABS_NC / R_ARM_MOVT_ABS 重定位，由链接器填最终地址；
//   * 外部导入（extern 声明 / C 运行时）就是 ELF 未定义符号。
//
// 该模型与 x64 后端一致，后续把"栈槽"换成寄存器分配时，只需要替换
// slotOffset / loadSlotTo / storeSlotFrom 三个入口。
//
// 暂不支持（报 B 错误后继续，便于一次看到全部问题）：
//   浮点常量与浮点运算、全局变量、间接调用、取地址/解引用、类型转换。
//
// 指令发码按"控制流 / 常量与传送 / 整数运算 / 位运算 / 访存"分成几个
// emit* 方法派发，避免单个函数过长（旧编译器的临时槽上限是 254）。
//
// 指令编码与 ELF32 写出见 src/backend/arm_encoder.y。
// ============================================================================

import "backend" { ByteEmitter, MirCodeGenerator }
import "mir" { MirCompareOp, MirFunction, MirInstr, MirOpcode, mir_function_symbol }
import "semantic" { SemanticContext, align_up }
import "fs"

export class ArmCodeGenerator implements MirCodeGenerator {
    var context: SemanticContext
    /* .text 字节缓冲与函数内标签表 */
    var text: ByteEmitter
    /* .rodata 字节缓冲与字符串标签表 */
    var rodata: ByteEmitter
    var encoder: ArmEncoder
    /* 函数符号 → .text 内偏移（写出目标文件时变成全局函数符号） */
    var functionOffsets: Map<string, int>
    /* 字符串内容 → 数据标签（同内容去重） */
    var stringCache: Map<string, string>
    var errors: int
    var dataCounter: int
    /* 当前函数帧大小（Return 生成尾声时使用） */
    var currentFrame: int
    /* cpu 变体：arm / arm7 / arm9 / m3 / m4 / m0 */
    var cpu: string

    init(context: SemanticContext, enable_registers: bool, cpu: string) {
        this.context = context
        this.text = new ByteEmitter()
        this.rodata = new ByteEmitter()
        this.cpu = cpu
        /* m3/m4 走 Thumb-2 编码，m0 走 Thumb-1（只有 16 位指令），
         * 其余（arm/arm7/arm9）走 A32 编码；三者实现同一套发射接口，
         * 指令选择完全复用。 */
        if cpu == "m0" {
            this.encoder = new Thumb1Encoder(this.text, cpu)
        } else if arm_cpu_is_thumb(cpu) {
            this.encoder = new Thumb2Encoder(this.text, cpu)
        } else {
            this.encoder = new ArmEncoder(this.text, cpu)
        }
        this.functionOffsets = new Map<string, int>()
        this.stringCache = new Map<string, string>()
        this.errors = 0
        this.dataCounter = 0
        this.currentFrame = 0
        /* enable_registers 目前不影响 arm 后端：第一版所有 vreg 都走栈槽，
         * 参数保留是为了与 x64 后端共用同一套驱动接口。 */
    }

    errorCount(): int {
        return this.errors
    }

    backendError(message: string) {
        this.errors += 1
        this.context.bag.error(this.context.currentSource, 0, 0, "B0032", message)
    }

    /* ---------------------------------------------------------------- 栈槽 */

    /* vreg → 栈槽偏移（相对 r11，恒为负）。
     * push {r11, lr} 之后 r11 == 旧 sp，所以槽从 r11-4 开始向下排。 */
    slotOffset(register: int): int {
        return -4 * (register + 1)
    }

    /* 把 vreg 读进目标寄存器 */
    loadSlotTo(register: int, target_register: int) {
        this.encoder.loadWord(target_register, ArmRegister.Fp, this.slotOffset(register))
    }

    /* 把源寄存器写回 vreg 的栈槽 */
    storeSlotFrom(register: int, source_register: int) {
        this.encoder.storeWord(source_register, ArmRegister.Fp, this.slotOffset(register))
    }

    /* 二元整数运算的公共形式：r0 = src1 op src2 */
    emitBinaryRegisters(instr: MirInstr, opcode: int) {
        this.loadSlotTo(instr.src1, ArmRegister.R0)
        this.loadSlotTo(instr.src2, ArmRegister.R1)
        this.encoder.dataRegister(ArmCondition.CondAl, opcode, false,
                                  ArmRegister.R0, ArmRegister.R0, ArmRegister.R1)
        this.storeSlotFrom(instr.dest, ArmRegister.R0)
    }

    /* ---------------------------------------------------------------- 函数 */

    generateFunction(function_node: MirFunction) {
        var mir = function_node
        /* extern 只有声明，没有函数体 */
        if mir.isExtern {
            return
        }
        if this.functionOffsets.has(mir.symbolName) {
            return
        }
        this.functionOffsets.set(mir.symbolName, this.text.position())
        /* 帧大小：每个 vreg 4 字节，向上对齐到 8（push {r11,lr} 也是 8 字节，
         * 因此 sp 在整个函数体内保持 AAPCS 要求的 8 字节对齐） */
        var frame = align_up(4 * mir.registerCount, 8)
        this.currentFrame = frame
        this.encoder.beginFunction(frame)
        this.encoder.pushRegisters((1 << ArmRegister.Fp) | (1 << ArmRegister.Lr))
        this.encoder.movRegister(ArmRegister.Fp, ArmRegister.Sp)
        if frame > 0 {
            this.encoder.subtractImmediate(ArmRegister.Sp, ArmRegister.Sp, frame)
        }
        this.storeParameters(mir)
        for instr in mir.instructions {
            this.emitInstruction(mir, instr)
        }
        /* 兜底返回：正常 MIR 末尾一定有 MoReturn */
        this.encoder.movImmediate(ArmRegister.R0, 0)
        this.emitEpilogue()
        /* ARMv4T/ARMv5TE：函数末尾铺文字池（Thumb-2 不用文字池，这里是空操作） */
        this.encoder.flushLiteralPool()
    }

    /* 形参落地：前 4 个来自 r0-r3，其余来自调用者栈（[r11 + 8] 起） */
    storeParameters(mir: MirFunction) {
        var index = 0
        while index < mir.parameters.length {
            if index < 4 {
                this.storeSlotFrom(mir.parameters[index], arm_call_argument_register(index))
            } else {
                this.encoder.loadWord(ArmRegister.R0, ArmRegister.Fp, 8 + 4 * (index - 4))
                this.storeSlotFrom(mir.parameters[index], ArmRegister.R0)
            }
            index += 1
        }
    }

    /* 尾声：恢复 sp，弹出帧指针并直接返回到 lr */
    emitEpilogue() {
        this.encoder.movRegister(ArmRegister.Sp, ArmRegister.Fp)
        this.encoder.popRegisters((1 << ArmRegister.Fp) | (1 << ArmRegister.Pc))
    }

    /* MIR 标签 → 函数内唯一的汇编标签（不同函数的同名标签不会互相冲突） */
    labelName(mir: MirFunction, label: string): string {
        return mir.symbolName + "$" + label
    }

    /* ---------------------------------------------------------------- 指令派发 */

    emitInstruction(mir: MirFunction, instr: MirInstr) {
        if this.emitControlInstruction(mir, instr) {
            return
        }
        if this.emitValueInstruction(instr) {
            return
        }
        if this.emitIntegerInstruction(instr) {
            return
        }
        if this.emitBitInstruction(instr) {
            return
        }
        if this.emitMemoryInstruction(instr) {
            return
        }
        this.backendError("MIR 指令尚未在 arm 后端实现编码：opcode=" + (string)instr.opcode)
    }

    /* 控制流：标签 / 跳转 / 条件跳转 / 调用 / 返回。返回 true 表示已处理。 */
    emitControlInstruction(mir: MirFunction, instr: MirInstr): bool {
        var opcode = instr.opcode
        if opcode == MirOpcode.MoNop {
            return true
        }
        if opcode == MirOpcode.MoLabel {
            this.text.bindLabel(this.labelName(mir, instr.target))
            return true
        }
        if opcode == MirOpcode.MoJump {
            this.encoder.branch(ArmCondition.CondAl, this.labelName(mir, instr.target))
            return true
        }
        if opcode == MirOpcode.MoJumpIfZero {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.encoder.compareImmediate(ArmRegister.R0, 0)
            this.encoder.branch(ArmCondition.CondEq, this.labelName(mir, instr.target))
            return true
        }
        if opcode == MirOpcode.MoJumpIfNotZero {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.encoder.compareImmediate(ArmRegister.R0, 0)
            this.encoder.branch(ArmCondition.CondNe, this.labelName(mir, instr.target))
            return true
        }
        if opcode == MirOpcode.MoCall || opcode == MirOpcode.MoCallMethod {
            this.emitCall(instr)
            return true
        }
        if opcode == MirOpcode.MoReturn {
            this.emitReturn(instr)
            return true
        }
        return false
    }

    /* 返回：整型结果放 r0（无结果时写 0），然后走尾声 */
    emitReturn(instr: MirInstr) {
        if instr.src1 >= 0 {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
        } else {
            this.encoder.movImmediate(ArmRegister.R0, 0)
        }
        this.emitEpilogue()
    }

    /* 常量、传送、比较：都是"算一个值再落槽"的简单形式。 */
    emitValueInstruction(instr: MirInstr): bool {
        var opcode = instr.opcode
        if opcode == MirOpcode.MoConstInt {
            this.encoder.movUnsigned(ArmRegister.R0, instr.intValue)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        if opcode == MirOpcode.MoConstString {
            /* 字符串是 C 字符串指针：先取 .rodata 里标签的地址 */
            var label = this.internString(instr.textValue)
            this.encoder.loadSymbolAddress(ArmRegister.R0, label)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        if opcode == MirOpcode.MoMove {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        if opcode == MirOpcode.MoCompare {
            /* dest = (src1 比较码 src2) ? 1 : 0，比较码在 intValue */
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.loadSlotTo(instr.src2, ArmRegister.R1)
            this.encoder.compareRegisters(ArmRegister.R0, ArmRegister.R1)
            this.encoder.setZeroOne(arm_compare_condition(instr.intValue),
                                    ArmRegister.R0)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        if opcode == MirOpcode.MoLogicalNot {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.encoder.compareImmediate(ArmRegister.R0, 0)
            this.encoder.setZeroOne(ArmCondition.CondEq, ArmRegister.R0)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        return false
    }

    /* 整数算术：加 / 减 / 乘 / 除 / 取模 / 取负 */
    emitIntegerInstruction(instr: MirInstr): bool {
        var opcode = instr.opcode
        if opcode == MirOpcode.MoAdd {
            this.emitBinaryRegisters(instr, ArmOpcode.OpAdd)
            return true
        }
        if opcode == MirOpcode.MoSub {
            this.emitBinaryRegisters(instr, ArmOpcode.OpSub)
            return true
        }
        if opcode == MirOpcode.MoMul {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.loadSlotTo(instr.src2, ArmRegister.R1)
            this.encoder.multiply(ArmRegister.R0, ArmRegister.R0, ArmRegister.R1)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        if opcode == MirOpcode.MoDiv {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.loadSlotTo(instr.src2, ArmRegister.R1)
            if this.encoder.supportsHardwareDivide() {
                this.encoder.divideSigned(ArmRegister.R0, ArmRegister.R0, ArmRegister.R1)
                this.storeSlotFrom(instr.dest, ArmRegister.R0)
            } else {
                /* ARMv4T/ARMv5TE：调 __aeabi_idiv，结果在 r0（调用会破坏 r0-r3/r12） */
                this.encoder.divideViaHelper(ArmRegister.R0)
                this.storeSlotFrom(instr.dest, ArmRegister.R0)
            }
            return true
        }
        if opcode == MirOpcode.MoMod {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.loadSlotTo(instr.src2, ArmRegister.R1)
            if this.encoder.supportsHardwareDivide() {
                /* 余数 = 被除数 - (被除数 / 除数) * 除数 */
                this.encoder.divideSigned(ArmRegister.Ip, ArmRegister.R0, ArmRegister.R1)
                this.encoder.multiply(ArmRegister.Ip, ArmRegister.Ip, ArmRegister.R1)
                this.encoder.subtractRegisters(ArmRegister.R0, ArmRegister.R0, ArmRegister.Ip)
                this.storeSlotFrom(instr.dest, ArmRegister.R0)
            } else {
                /* 没有硬件除法时，调用会破坏 r0/r1，所以先把商落槽，再从槽里把
                 * 被除数 / 除数 / 商重新装回寄存器算余数 */
                this.encoder.divideViaHelper(ArmRegister.R0)
                this.storeSlotFrom(instr.dest, ArmRegister.R0)
                this.loadSlotTo(instr.src1, ArmRegister.R0)
                this.loadSlotTo(instr.src2, ArmRegister.R1)
                this.loadSlotTo(instr.dest, ArmRegister.R2)
                this.encoder.multiply(ArmRegister.R2, ArmRegister.R2, ArmRegister.R1)
                this.encoder.subtractRegisters(ArmRegister.R0, ArmRegister.R0, ArmRegister.R2)
                this.storeSlotFrom(instr.dest, ArmRegister.R0)
            }
            return true
        }
        if opcode == MirOpcode.MoNeg {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.encoder.negateRegister(ArmRegister.R0, ArmRegister.R0)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        return false
    }

    /* 位运算：与 / 或 / 异或 / 取反 / 左移 / 算术右移 */
    emitBitInstruction(instr: MirInstr): bool {
        var opcode = instr.opcode
        if opcode == MirOpcode.MoBitAnd {
            this.emitBinaryRegisters(instr, ArmOpcode.OpAnd)
            return true
        }
        if opcode == MirOpcode.MoBitOr {
            this.emitBinaryRegisters(instr, ArmOpcode.OpOrr)
            return true
        }
        if opcode == MirOpcode.MoBitXor {
            this.emitBinaryRegisters(instr, ArmOpcode.OpEor)
            return true
        }
        if opcode == MirOpcode.MoBitNot {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.encoder.complementRegister(ArmRegister.R0, ArmRegister.R0)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        if opcode == MirOpcode.MoShl {
            this.emitShift(instr, ArmShift.ShiftLsl)
            return true
        }
        if opcode == MirOpcode.MoShr {
            this.emitShift(instr, ArmShift.ShiftAsr)
            return true
        }
        return false
    }

    /* 移位：计数在寄存器里（强度削弱后可能是立即数） */
    emitShift(instr: MirInstr, shift_kind: int) {
        this.loadSlotTo(instr.src1, ArmRegister.R0)
        if instr.src2 >= 0 {
            this.loadSlotTo(instr.src2, ArmRegister.R1)
        } else {
            this.encoder.movImmediate(ArmRegister.R1, instr.intValue)
        }
        this.encoder.shiftRegister(ArmRegister.R0, ArmRegister.R0, ArmRegister.R1, shift_kind)
        this.storeSlotFrom(instr.dest, ArmRegister.R0)
    }

    /* 对象：分配 / 读字段 / 写字段 */
    emitMemoryInstruction(instr: MirInstr): bool {
        var opcode = instr.opcode
        if opcode == MirOpcode.MoNewObject {
            /* calloc(1, size)：零初始化对象块（与 x64 后端保持同一对象模型），
             * 字段默认值随后由 StoreField 写入 */
            this.encoder.movImmediate(ArmRegister.R0, 1)
            this.encoder.movUnsigned(ArmRegister.R1, instr.intValue)
            this.encoder.branchLink("calloc")
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        if opcode == MirOpcode.MoLoadField {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.encoder.loadWord(ArmRegister.R0, ArmRegister.R0, instr.intValue)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
            return true
        }
        if opcode == MirOpcode.MoStoreField {
            this.loadSlotTo(instr.src1, ArmRegister.R0)
            this.loadSlotTo(instr.src2, ArmRegister.R1)
            this.encoder.storeWord(ArmRegister.R1, ArmRegister.R0, instr.intValue)
            return true
        }
        return false
    }

    /* 调用：AAPCS32 只支持前 4 个实参走寄存器，其余实参走栈（本版不实现）。 */
    emitCall(instr: MirInstr) {
        if instr.symbol == "__builtin_print" || instr.symbol == "__builtin_println" {
            this.emitBuiltinPrint(instr)
            return
        }
        if instr.arguments.length > 4 {
            this.backendError("arm 后端暂不支持超过 4 个实参的调用：" + instr.symbol)
            return
        }
        var index = 0
        while index < instr.arguments.length {
            this.loadSlotTo(instr.arguments[index], arm_call_argument_register(index))
            index += 1
        }
        this.encoder.branchLink(instr.symbol)
        if instr.dest >= 0 {
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
        }
    }

    /* 内建输出：逐个字符串 puts，空格分隔；println 末尾补换行。
     * 字符串在 MIR 里就是 C 字符串指针（ConstString 取 .rodata 标签地址）。 */
    emitBuiltinPrint(instr: MirInstr) {
        var index = 0
        while index < instr.arguments.length {
            if index > 0 {
                this.encoder.movImmediate(ArmRegister.R0, 32)
                this.encoder.branchLink("putchar")
            }
            this.loadSlotTo(instr.arguments[index], ArmRegister.R0)
            this.encoder.branchLink("puts")
            index += 1
        }
        if instr.symbol == "__builtin_println" {
            this.encoder.movImmediate(ArmRegister.R0, 10)
            this.encoder.branchLink("putchar")
        }
        if instr.dest >= 0 {
            this.encoder.movImmediate(ArmRegister.R0, 0)
            this.storeSlotFrom(instr.dest, ArmRegister.R0)
        }
    }

    /* ---------------------------------------------------------------- 数据 */

    /* 字符串常量进 .rodata：同内容去重，返回数据标签。
     * 标签用 .L 前缀（GNU as 的局部标签约定），避免与用户符号重名。 */
    internString(text_value: string): string {
        if this.stringCache.has(text_value) {
            return this.stringCache[text_value]
        }
        this.dataCounter += 1
        var label = ".Lstr_" + (string)this.dataCounter
        this.rodata.bindLabel(label)
        var index = 0
        while index < text_value.length {
            this.rodata.emitByte(text_value.charCodeAt(index))
            index += 1
        }
        /* C 字符串约定：末尾补 0 */
        this.rodata.emitByte(0)
        this.stringCache.set(text_value, label)
        return label
    }

    /* ---------------------------------------------------------------- 入口 */

    /* ARM 目标文件不生成入口桩（可重定位目标文件的入口由链接器决定），返回 0。 */
    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int {
        return 0
    }

    /* 回填所有函数内分支：ARM 的分支偏移相对"当前指令 + 8"。
     * 指向函数/外部符号的 bl 不回填，留给 ELF 的 R_ARM_CALL。 */
    resolveLocalLabels() {
        for fixup in this.encoder.fixups {
            if fixup.kind == ArmFixupKind.AfkBranch {
                var target = this.text.labelOffset(fixup.name)
                if target < 0 {
                    this.backendError("arm 分支目标缺失：" + fixup.name)
                    continue
                }
                this.encoder.patchBranch(fixup.position, target - (fixup.position + 8))
                continue
            }
            if arm_fixup_is_local(fixup.kind) {
                continue
            }
            if this.functionOffsets.has(fixup.name) {
                continue
            }
            /* EABI 运行时符号（__aeabi_idiv 等）：本单元若定义了同名 YI 函数，
             * 就改指向它的 MIR 修饰名，这样静态可执行文件也能直接调用 */
            var mangled = mir_function_symbol("", fixup.name)
            if this.functionOffsets.has(mangled) {
                fixup.name = mangled
            }
        }
        if this.encoder.truncatedBranches > 0 {
            this.backendError("m0 分支超出 Thumb-1 的 ±2KB 范围（" +
                              (string)this.encoder.truncatedBranches + " 处），请拆分函数")
        }
        this.emitSoftDivideHelper()
    }

    /* ---------------------------------------------------------------- 软件除法 */

    /* ARMv4T / ARMv5TE 没有 sdiv，也没有可依赖的运行时库：
     * 在 .text 末尾铺一段内联的有符号除法助手，并把所有 bl 占位补成指向它。
     * 约定：r0 = 被除数，r1 = 除数；返回 r0 = 商（余数在 r2）。
     * 只用到 mov / cmp / rsb / eor / adc / sub / 条件执行，ARMv4T 全支持。 */
    emitSoftDivideHelper() {
        if this.encoder.softDivCalls.length == 0 {
            return
        }
        var helper = this.text.position()
        var zero_branch = this.text.position() + 4 * 6
        this.text.emitInt32(0xE92D4010)               /* push {r4, lr} */
        this.text.emitInt32(0xE0204001)               /* eor r4, r0, r1 */
        this.text.emitInt32(0xE3500000)               /* cmp r0, #0 */
        this.text.emitInt32(0xB2600000)               /* rsblt r0, r0, #0 */
        this.text.emitInt32(0xE3510000)               /* cmp r1, #0 */
        this.text.emitInt32(0xB2611000)               /* rsblt r1, r1, #0 */
        var zero_check = this.text.position()
        /* cmp r1, #0 ; beq .Lzero（位移稍后回填） */
        this.text.emitInt32(0xE3510000)
        var beq_position = this.text.position()
        this.text.emitInt32(0x0A000000)
        this.text.emitInt32(0xE3A02000)               /* mov r2, #0 */
        this.text.emitInt32(0xE3A03000)               /* mov r3, #0 */
        this.text.emitInt32(0xE3A0C020)               /* mov ip, #32 */
        var loop = this.text.position()
        this.text.emitInt32(0xE1B00080)               /* movs r0, r0, lsl #1 */
        this.text.emitInt32(0xE0B22002)               /* adcs r2, r2, r2 */
        this.text.emitInt32(0xE1520001)               /* cmp r2, r1 */
        this.text.emitInt32(0x20422001)               /* subhs r2, r2, r1 */
        this.text.emitInt32(0xE0B33003)               /* adcs r3, r3, r3 */
        this.text.emitInt32(0xE25CC001)               /* subs ip, ip, #1 */
        var bne_position = this.text.position()
        this.text.emitInt32(0x1A000000)               /* bne loop */
        this.text.emitInt32(0xE1A00003)               /* mov r0, r3 */
        this.text.emitInt32(0xE3540000)               /* cmp r4, #0 */
        this.text.emitInt32(0xB2600000)               /* rsblt r0, r0, #0 */
        this.text.emitInt32(0xE8BD8010)               /* pop {r4, pc} */
        var zero_label = this.text.position()
        this.text.emitInt32(0xE3A00000)               /* mov r0, #0 */
        this.text.emitInt32(0xE8BD8010)               /* pop {r4, pc} */
        /* 回填内部两个分支 */
        this.text.buffer.setUint32(bne_position,
                                   (this.text.buffer.getUint32(bne_position) & 0xFF000000) |
                                   (((loop - (bne_position + 8)) / 4) & 0xFFFFFF))
        this.text.buffer.setUint32(beq_position,
                                   (this.text.buffer.getUint32(beq_position) & 0xFF000000) |
                                   (((zero_label - (beq_position + 8)) / 4) & 0xFFFFFF))
        /* 回填所有调用点 */
        for call in this.encoder.softDivCalls {
            this.text.buffer.setUint32(call,
                                       (this.text.buffer.getUint32(call) & 0xFF000000) |
                                       (((helper - (call + 8)) / 4) & 0xFFFFFF))
        }
        this.encoder.softDivCalls = []
    }

    /* ---------------------------------------------------------------- 落盘 */

    /* 写出 ELF32 可重定位目标文件（.y → .o） */
    writeObject(path: string): bool {
        var writer = new ArmElfWriter(this)
        return writer.writeObject(path)
    }

    /* 写出 ELF32 可执行文件（ET_EXEC / EM_ARM / EABI5，Linux 静态程序）。
     * 与目标文件的区别：基址固定为 0x10000，所有跨符号引用在写出时直接算成
     * 绝对地址 / 相对偏移写死，产物不带符号表与重定位表。 */
    writeExecutable(path: string): bool {
        var writer = new ArmElfExecWriter(this)
        return writer.write(path)
    }
}

// ============================================================================
// ELF32 可执行文件写出（Linux / ARM，静态程序）
//
// 与目标文件写出器（ArmElfWriter）的区别：
//   * 目标文件是"可重定位"的：.text 从文件里的某个偏移开始，跨符号引用登记成
//     .rel.text 条目，最终地址由链接器决定；
//   * 可执行文件是"已定位"的：固定基址 0x10000，本写出器把 R_ARM_CALL /
//     R_ARM_MOVW_ABS_NC / R_ARM_MOVT_ABS 三类引用当场算成具体数值写回指令里，
//     因此不需要（也不再输出）重定位表。
//
// 布局（单 PT_LOAD，R＋W＋X，整文件映射）：
//   ELF32 头(52) + 程序头(32) + 对齐填充 + _start 桩(12) + 对齐填充 +
//   .text + .rodata
// 因为 p_offset = 0 且 p_vaddr = 0x10000，所以
//   虚拟地址 = 0x10000 + 文件内偏移
// 这一条关系是所有地址计算的基础。
//
// 不生成 .data：arm 后端目前不支持全局变量（没有全局初值表）；
// 将来后端补上全局变量后，在这里按"每个全局 4 字节"追加一段即可。
// ============================================================================

/* ELF32 可执行文件的固定布局参数 */
export enum ArmExecLayout: int {
    /* 映像基址：0x10000 以下在 Linux 上一般留给内核 / 系统映射，避开即可 */
    ExecImageBase = 0x10000,
    /* 页大小：p_align 与 p_memsz 都按它对齐 */
    ExecPageSize = 0x1000,
    /* 桩与 .text 的对齐（16 字节，兼顾 A32 指令 4 字节对齐与缓存行） */
    ExecAlign = 16,
    /* _start 桩长度：bl main / mov r7,#1 / svc #0 共 3 条 32 位指令 */
    ExecStubSize = 12
}

export class ArmElfExecWriter {
    var code: ArmCodeGenerator
    /* 映像基址：虚拟地址 = 基址 + 文件内偏移 */
    var imageBase: int = 0
    /* 各段在文件内的起始偏移 */
    var stubOffset: int = 0
    var textOffset: int = 0
    var rodataOffset: int = 0
    /* p_filesz / p_memsz */
    var fileSize: int = 0
    var imageSize: int = 0
    /* 是否已经报过错（报错后不再继续写出，避免产出半成品） */
    var failed: bool = false

    init(code: ArmCodeGenerator) {
        this.code = code
        this.imageBase = ArmExecLayout.ExecImageBase
    }

    /* 写出可执行文件；成功返回 true。 */
    write(path: string): bool {
        var main_offset = this.findMainOffset()
        if main_offset < 0 {
            this.fail("找不到程序入口函数 '" + arm_main_symbol_name() + "'")
            return false
        }
        this.computeLayout()
        this.patchCallFixups()
        this.patchDataFixups()
        if this.failed {
            return false
        }
        var out = new Buffer()
        this.writeElfHeader(out)
        this.writeProgramHeader(out)
        this.writeSegmentData(out, main_offset)
        fs.write_bytes(path, out)
        return true
    }

    /* 文件内布局：头(52+32) → 桩 → .text → .rodata */
    computeLayout() {
        var header_size = 52 + 32
        this.stubOffset = align_up(header_size, ArmExecLayout.ExecAlign)
        this.textOffset = align_up(this.stubOffset + ArmExecLayout.ExecStubSize,
                                   ArmExecLayout.ExecAlign)
        this.rodataOffset = align_up(this.textOffset + this.code.text.length(), 4)
        this.fileSize = align_up(this.rodataOffset + this.code.rodata.length(), 4)
        this.imageSize = align_up(this.fileSize, ArmExecLayout.ExecPageSize)
    }

    /* 入口函数在 .text 内的偏移；未定义时返回 -1 */
    findMainOffset(): int {
        var symbol_name = arm_main_symbol_name()
        if !this.code.functionOffsets.has(symbol_name) {
            return -1
        }
        return this.code.functionOffsets[symbol_name]
    }

    /* ------------------------------------------------------------ 引用解析 */

    /* bl 的 imm24 回填：ARM 的分支偏移相对"本指令 + 8"（流水线预取约定）。
     * 目标与指令都在 .text 内，基址与 textOffset 在相减时抵消，所以直接用
     * .text 内偏移相减即可。指向外部符号（puts / calloc 等）的调用在静态
     * 可执行文件里无法解析，报错提示改用目标文件。 */
    patchCallFixups() {
        for fixup in this.code.encoder.fixups {
            if fixup.kind != ArmFixupKind.AfkCall && fixup.kind != ArmFixupKind.AfkThumbCall {
                continue
            }
            if !this.code.functionOffsets.has(fixup.name) {
                this.fail("arm 可执行文件不支持外部符号 '" + fixup.name +
                          "'（请用 --emit=obj 生成目标文件后与运行时链接）")
                continue
            }
            var delta = this.code.functionOffsets[fixup.name] - (fixup.position + 8)
            this.code.encoder.patchBranch(fixup.position, delta)
        }
    }

    /* movw + movt 的 16 位立即数回填：把 .rodata 标签解析成绝对地址。
     * 两条指令各改半个字（movw 低 16 位、movt 高 16 位），拼起来就是完整地址。 */
    patchDataFixups() {
        for fixup in this.code.encoder.fixups {
            if fixup.kind == ArmFixupKind.AfkAbs32 {
                /* ARMv4T/ARMv5TE 的文字池地址字：直接写 32 位绝对地址 */
                var pool_label = this.code.rodata.labelOffset(fixup.name)
                if pool_label < 0 {
                    this.fail("arm 可执行文件缺少数据标签 '" + fixup.name + "'")
                    continue
                }
                this.code.text.patchInt32(fixup.position,
                                          this.imageBase + this.rodataOffset + pool_label)
                continue
            }
            if fixup.kind != ArmFixupKind.AfkMovw && fixup.kind != ArmFixupKind.AfkMovt &&
               fixup.kind != ArmFixupKind.AfkThumbMovw &&
               fixup.kind != ArmFixupKind.AfkThumbMovt {
                continue
            }
            var label_offset = this.code.rodata.labelOffset(fixup.name)
            if label_offset < 0 {
                this.fail("arm 可执行文件缺少数据标签 '" + fixup.name + "'")
                continue
            }
            var address = this.imageBase + this.rodataOffset + label_offset
            if fixup.kind == ArmFixupKind.AfkMovw || fixup.kind == ArmFixupKind.AfkThumbMovw {
                this.code.encoder.patchMovHalf(fixup.position, address & 0xFFFF)
            } else {
                this.code.encoder.patchMovHalf(fixup.position, (address >> 16) & 0xFFFF)
            }
        }
    }

    /* ------------------------------------------------------------ 写出 */

    /* ELF32 文件头（52 字节）：ET_EXEC / EM_ARM / EF_ARM_EABI_VER5 */
    writeElfHeader(out: Buffer) {
        /* e_ident：魔数 + 32 位 + 小端 + 版本 + System V ABI */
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
        out.writeUint16LE(2)          /* e_type：ET_EXEC */
        out.writeUint16LE(40)         /* e_machine：EM_ARM */
        out.writeUint32LE(1)          /* e_version */
        /* 入口就是 _start 桩；m4 是 Thumb 代码，入口地址 bit0 必须置 1 */
        var entry = this.imageBase + this.stubOffset
        if arm_cpu_is_thumb(this.code.cpu) {
            entry = entry | 1
        }
        out.writeUint32LE(entry)
        out.writeUint32LE(52)         /* e_phoff：程序头紧跟文件头 */
        out.writeUint32LE(0)          /* e_shoff：没有节表 */
        out.writeUint32LE(0x05000000) /* e_flags：EF_ARM_EABI_VER5 */
        out.writeUint16LE(52)         /* e_ehsize */
        out.writeUint16LE(32)         /* e_phentsize */
        out.writeUint16LE(1)          /* e_phnum：单 PT_LOAD */
        out.writeUint16LE(0)          /* e_shentsize */
        out.writeUint16LE(0)          /* e_shnum */
        out.writeUint16LE(0)          /* e_shstrndx */
    }

    /* 程序头（32 字节）：单 PT_LOAD，R+W+X，从文件头开始整段映射 */
    writeProgramHeader(out: Buffer) {
        out.writeUint32LE(1)                             /* p_type：PT_LOAD */
        out.writeUint32LE(0)                             /* p_offset */
        out.writeUint32LE(this.imageBase)                /* p_vaddr */
        out.writeUint32LE(this.imageBase)                /* p_paddr */
        out.writeUint32LE(this.fileSize)                 /* p_filesz */
        out.writeUint32LE(this.imageSize)                /* p_memsz：按页对齐 */
        out.writeUint32LE(7)                             /* p_flags：R|W|X */
        out.writeUint32LE(ArmExecLayout.ExecPageSize)    /* p_align */
    }

    /* 桩 + .text + .rodata（段间用 0 填充到对齐位置） */
    writeSegmentData(out: Buffer, main_offset: int) {
        while out.length() < this.stubOffset {
            out.writeUint8(0)
        }
        this.writeStartStub(out, main_offset)
        while out.length() < this.textOffset {
            out.writeUint8(0)
        }
        out.writeBytes(this.code.text.bytes())
        while out.length() < this.rodataOffset {
            out.writeUint8(0)
        }
        out.writeBytes(this.code.rodata.bytes())
        while out.length() < this.fileSize {
            out.writeUint8(0)
        }
    }

    /* _start 桩（ARM EABI，静态程序，不依赖 libc）：
     *   A32：bl main / mov r7, #1 / svc #0
     *   Thumb（m3/m4/m0）：bl main（4 字节）/ movs r7, #1 / svc #0
     * Thumb-1（m0）的 BL 与 Thumb-2 是同一编码，所以这里不区分。
     * 返回码留在 r0，作为 exit 的参数。 */
    writeStartStub(out: Buffer, main_offset: int) {
        var target = this.textOffset + main_offset
        if arm_cpu_is_thumb(this.code.cpu) {
            /* Thumb BL：偏移相对 PC（本指令 + 4），指令 4 字节 */
            var offset = target - (this.stubOffset + 4)
            var s = (offset >> 24) & 1
            var i1 = (offset >> 23) & 1
            var i2 = (offset >> 22) & 1
            var j1 = ((i1 ^ s) ^ 1) & 1
            var j2 = ((i2 ^ s) ^ 1) & 1
            var hw1 = 0xF000 | (s << 10) | ((offset >> 12) & 0x3FF)
            var hw2 = 0xD000 | (j1 << 13) | (j2 << 11) | ((offset >> 1) & 0x7FF)
            out.writeUint16LE(hw1)
            out.writeUint16LE(hw2)
            out.writeUint16LE(0x2701)   /* movs r7, #1（exit 系统调用号） */
            out.writeUint16LE(0xDF00)   /* svc #0 */
            return
        }
        var delta = target - (this.stubOffset + 8)
        out.writeUint32LE(0xEB000000 | ((delta / 4) & 0xFFFFFF))   /* bl main */
        out.writeUint32LE(0xE3A07001)                             /* mov r7, #1 */
        out.writeUint32LE(0xEF000000)                             /* svc #0 */
    }

    /* 报错并标记失败（复用代码生成器的 B0032 诊断通道） */
    fail(message: string) {
        this.failed = true
        this.code.backendError(message)
    }
}

/* 入口函数的 MIR 符号名（与 mir_function_symbol("", "main") 一致） */
export function arm_main_symbol_name(): string {
    return "_YI_F_main"
}

/* MIR 比较码 → ARM 条件码 */
export function arm_compare_condition(compare_code: int): int {
    if compare_code == MirCompareOp.McEq {
        return ArmCondition.CondEq
    }
    if compare_code == MirCompareOp.McNe {
        return ArmCondition.CondNe
    }
    if compare_code == MirCompareOp.McLt {
        return ArmCondition.CondLt
    }
    if compare_code == MirCompareOp.McLe {
        return ArmCondition.CondLe
    }
    if compare_code == MirCompareOp.McGt {
        return ArmCondition.CondGt
    }
    if compare_code == MirCompareOp.McGe {
        return ArmCondition.CondGe
    }
    return ArmCondition.CondEq
}

/* AAPCS32 的前 4 个整数实参寄存器 */
export function arm_call_argument_register(index: int): int {
    if index == 0 {
        return ArmRegister.R0
    }
    if index == 1 {
        return ArmRegister.R1
    }
    if index == 2 {
        return ArmRegister.R2
    }
    return ArmRegister.R3
}
