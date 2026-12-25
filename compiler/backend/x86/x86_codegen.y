// ============================================================================
// compiler / backend —— x86（i386，32 位）代码生成器
//
// 目标：COFF32 目标文件（.obj / .o），可交给外部 i386 链接器（MSVC link / GNU ld）
// 链接；32 位 PE 链接器暂未实现，因此 writeExecutable 只报错提示改用 --emit=obj。
//
// 指令选择模型（正确优先，性能后续提升，与 x64 后端保持同构）：
//   * 每个虚拟寄存器占一个 4 字节栈槽，偏移 -4*(vreg+1)，基址 ebp；
//   * 序言 push ebp; mov ebp,esp; sub esp,frame；收尾 leave; ret；
//   * 运算统一走 eax/ecx 中转（除法走 eax:edx），不生成汇编文本，直接发射字节；
//   * 调用约定 cdecl：实参从右到左压栈、调用者清栈、返回值在 eax；
//     外部函数（extern）在目标文件里是 COFF 未定义符号，由链接器解析；
//   * 字符串常量写 .rdata（C 字符串，末尾补 0），取地址用 mov eax, offset 符号
//     （COFF IMAGE_REL_I386_DIR32 绝对地址重定位）。
//
// 栈对齐：序言让 frame ≡ 8 (mod 16)，于是进入函数体后 esp ≡ 0 (mod 16)；
//   每次调用前再把实参区补齐到 16 的倍数，保证被调函数（msvcrt 的 printf 等）
//   看到对齐的栈。寄存器分配暂未接入，enable_registers 参数仅保留接口一致。
//
// 指令覆盖（本轮补齐的部分）：
//   ✓ 整数算术 / 位运算 / 比较 / 分支 / 调用（直接 + 间接）
//   ✓ 对象分配与字段读写、is 判定
//   ✓ 全局变量读写与取地址（.data + DIR32 绝对地址重定位）
//   ✓ 指针：取栈槽地址、间接读写、按字节读写
//   ✓ 原生数组：new T[n]、按下标宽度读写
//   ✓ 函数地址（MoFunctionAddress）
//   ✗ 浮点（MoConstFloat / 浮点转换）——需要 x87，暂未实现
//   ✗ 字符串对象（拼接、各 String 方法、整数转字符串）
//   ✗ Vector / Map 容器、闭包、接口派发
//   未覆盖的指令会报 B0032 并带上 opcode，便于对照 mir_instr.y 扩展。
// ============================================================================

import "backend" { ByteEmitter, FixupKind, MirCodeGenerator }
import "mir" { MirCompareOp, MirFunction, MirInstr, MirOpcode }
import "semantic" { SemanticContext, align_up }

export class X86CodeGenerator implements MirCodeGenerator {
    var context: SemanticContext
    var emitter: ByteEmitter
    var dataEmitter: ByteEmitter
    var encoder: X86Encoder
    /* 函数符号 → .text 内偏移 */
    var functionOffsets: Map<string, int>
    /* 字符串内容 → .rdata 数据标签（同内容去重） */
    var stringCache: Map<string, string>
    var errors: int
    var dataCounter: int
    /* 全局变量 → 初值（.data 节由 COFF32 写出器分配，每个占 8 字节） */
    var globalInitials: Map<string, int> = new Map<string, int>()

    init(context: SemanticContext, enable_registers: bool) {
        this.context = context
        this.emitter = new ByteEmitter()
        this.dataEmitter = new ByteEmitter()
        this.encoder = new X86Encoder(this.emitter)
        this.functionOffsets = new Map<string, int>()
        this.stringCache = new Map<string, string>()
        this.errors = 0
        this.dataCounter = 0
        this.globalInitials = new Map<string, int>()
    }

    /* 登记全局变量（初值只支持整数字面量，其余按 0） */
    declareGlobal(symbol_name: string, initial: int) {
        if !this.globalInitials.has(symbol_name) {
            this.globalInitials.set(symbol_name, initial)
        }
    }

    errorCount(): int {
        return this.errors
    }

    /* 后端错误：记一条诊断，继续处理后续指令（不让单个未实现指令中断整份编译） */
    backendError(message: string) {
        this.errors += 1
        this.context.bag.error(this.context.currentSource, 0, 0, "B0032", message)
    }

    /* 写出 COFF32 目标文件（.y → .obj） */
    writeObject(path: string): bool {
        var writer = new Coff32Writer(this)
        return writer.writeObject(path)
    }

    /* 32 位 PE 链接器暂未实现：只提示改用目标文件模式 */
    writeExecutable(path: string): bool {
        this.backendError("x86 后端暂不支持直接生成 PE32 可执行文件，请使用 --emit=obj 输出 COFF32 目标文件")
        return false
    }

    /* vreg → 栈槽偏移：每个 vreg 4 字节，从 rbp-4 往下排 */
    slotFor(register: int): int {
        return -4 * (register + 1)
    }

    /* 把 vreg 读到物理寄存器 */
    loadTo(register: int, target_register: int) {
        this.encoder.loadRegFromStack(target_register, this.slotFor(register))
    }

    /* 把物理寄存器写回 vreg */
    storeFrom(register: int, source_register: int) {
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
        this.functionOffsets.set(mir.symbolName, this.emitter.position())
        /* 栈帧：局部槽向上取整到 16，再 +8 让 esp 在函数体内 16 字节对齐 */
        var frame = align_up(mir.registerCount * 4, 16) + 8
        this.encoder.prologue(frame)
        /* 形参：cdecl 下第 i 个实参在 [ebp + 8 + 4*i]，落进各自的栈槽 */
        var parameter_index = 0
        while parameter_index < mir.parameters.length {
            this.encoder.loadRegFromStack(REG_EAX, 8 + 4 * parameter_index)
            this.storeFrom(mir.parameters[parameter_index], REG_EAX)
            parameter_index += 1
        }
        for instr in mir.instructions {
            this.emitInstruction(mir, instr)
        }
        /* 兜底返回（正常路径由 MoReturn 负责） */
        this.encoder.movRegImm(REG_EAX, 0)
        this.encoder.epilogue()
    }

    /* 函数内标签加符号前缀，避免不同函数同名标签互相覆盖 */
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
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.testRegReg(REG_EAX)
            this.encoder.jcc(X86_CC_E, this.labelName(mir, instr.target))
            return
        }
        if opcode == MirOpcode.MoJumpIfNotZero {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.testRegReg(REG_EAX)
            this.encoder.jcc(X86_CC_NE, this.labelName(mir, instr.target))
            return
        }
        if opcode == MirOpcode.MoConstInt {
            this.encoder.movRegImm(REG_EAX, instr.intValue)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoConstString {
            var label = this.internString(instr.textValue)
            this.encoder.movRegSymbol(REG_EAX, label)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoMove {
            this.loadTo(instr.src1, REG_EAX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoAdd {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.addRegReg(REG_EAX, REG_ECX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoSub {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.subRegReg(REG_EAX, REG_ECX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoMul {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.imulRegReg(REG_EAX, REG_ECX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoDiv {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.idivReg(REG_ECX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoMod {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.idivReg(REG_ECX)
            /* idiv 的余数在 edx */
            this.encoder.movRegReg(REG_EAX, REG_EDX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoNeg {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.negReg(REG_EAX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoBitNot {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.notReg(REG_EAX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoBitAnd {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.andRegReg(REG_EAX, REG_ECX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoBitOr {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.orRegReg(REG_EAX, REG_ECX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoBitXor {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.xorRegReg(REG_EAX, REG_ECX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoShl {
            this.loadTo(instr.src1, REG_EAX)
            this.loadShiftCount(instr)
            this.encoder.shlRegCl(REG_EAX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoShr {
            this.loadTo(instr.src1, REG_EAX)
            this.loadShiftCount(instr)
            this.encoder.sarRegCl(REG_EAX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoLogicalNot {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.testRegReg(REG_EAX)
            this.encoder.setcc(X86_CC_E, REG_EAX)
            this.encoder.movzxReg8(REG_EAX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoCompare {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.cmpRegReg(REG_EAX, REG_ECX)
            this.encoder.setcc(compare_condition_code_x86(instr.intValue), REG_EAX)
            this.encoder.movzxReg8(REG_EAX)
            this.storeFrom(instr.dest, REG_EAX)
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
        if opcode == MirOpcode.MoCallIndirect {
            this.emitCallIndirect(instr)
            return
        }
        if opcode == MirOpcode.MoReturn {
            if instr.src1 >= 0 {
                this.loadTo(instr.src1, REG_EAX)
            } else {
                this.encoder.movRegImm(REG_EAX, 0)
            }
            this.encoder.epilogue()
            return
        }
        if opcode == MirOpcode.MoNewObject {
            this.emitNewObject(instr)
            return
        }
        if opcode == MirOpcode.MoLoadField {
            /* 基址在 src1：先取出对象指针，再按偏移读字段 */
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.loadRegFromRegDisp(REG_EAX, REG_EAX, instr.intValue)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoStoreField {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.storeRegToRegDisp(REG_EAX, REG_ECX, instr.intValue)
            return
        }
        /* ---- 全局变量：32 位没有 rip 相对寻址，改用绝对地址（DIR32 重定位） ---- */
        if opcode == MirOpcode.MoLoadGlobal {
            this.encoder.movRegSymbolKind(REG_ECX, instr.symbol, FixupKind.FkGlobal)
            this.encoder.loadRegFromRegDisp(REG_EAX, REG_ECX, 0)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoStoreGlobal {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.movRegSymbolKind(REG_ECX, instr.symbol, FixupKind.FkGlobal)
            this.encoder.storeRegToRegDisp(REG_ECX, REG_EAX, 0)
            return
        }
        if opcode == MirOpcode.MoAddressOfGlobal {
            this.encoder.movRegSymbolKind(REG_EAX, instr.symbol, FixupKind.FkGlobal)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoFunctionAddress {
            this.encoder.movRegSymbolKind(REG_EAX, instr.symbol, FixupKind.FkFunction)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        /* ---- 指针：取栈槽地址 / 间接读写 ---- */
        if opcode == MirOpcode.MoAddressOf {
            this.encoder.leaRegFromStack(REG_EAX, this.slotFor(instr.src1))
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoLoadIndirect {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.loadRegFromRegDisp(REG_EAX, REG_EAX, 0)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoStoreIndirect {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.storeRegToRegDisp(REG_EAX, REG_ECX, 0)
            return
        }
        if opcode == MirOpcode.MoLoadIndirectByte {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.loadByteFromRegDisp(REG_EAX, REG_EAX, 0)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoStoreIndirectByte {
            this.loadTo(instr.src1, REG_EAX)
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.storeByteToRegDisp(REG_EAX, REG_ECX, 0)
            return
        }
        /* ---- 运行期类型判定：对象头 [0] 是类 id ---- */
        if opcode == MirOpcode.MoIsInstance {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.loadRegFromRegDisp(REG_EAX, REG_EAX, 0)
            this.encoder.movRegImm(REG_ECX, instr.intValue)
            this.encoder.cmpRegReg(REG_EAX, REG_ECX)
            this.encoder.setcc(X86_CC_E, REG_EAX)
            this.encoder.movzxReg8(REG_EAX)
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        /* ---- 原生数组：对象 data 字段 @48，按下标宽度紧凑访问 ---- */
        if opcode == MirOpcode.MoArrayLoad {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.loadRegFromRegDisp(REG_ECX, REG_EAX, 48)
            this.loadTo(instr.src2, REG_EDX)
            if instr.intValue == 1 {
                this.encoder.addRegReg(REG_ECX, REG_EDX)
                this.encoder.loadByteFromRegDisp(REG_EAX, REG_ECX, 0)
            } else {
                this.encoder.shlRegImm(REG_EDX, element_shift(instr.intValue))
                this.encoder.addRegReg(REG_ECX, REG_EDX)
                this.encoder.loadRegFromRegDisp(REG_EAX, REG_ECX, 0)
            }
            this.storeFrom(instr.dest, REG_EAX)
            return
        }
        if opcode == MirOpcode.MoArrayStore {
            this.loadTo(instr.src1, REG_EAX)
            this.encoder.loadRegFromRegDisp(REG_ECX, REG_EAX, 48)
            this.loadTo(instr.src2, REG_EDX)
            if instr.intValue == 1 {
                this.encoder.addRegReg(REG_ECX, REG_EDX)
            } else {
                this.encoder.shlRegImm(REG_EDX, element_shift(instr.intValue))
                this.encoder.addRegReg(REG_ECX, REG_EDX)
            }
            /* 地址已经算好放在 ecx，再取值写入，避免占用第 4 个寄存器 */
            this.loadTo(instr.arguments[0], REG_EAX)
            if instr.intValue == 1 {
                this.encoder.storeByteToRegDisp(REG_ECX, REG_EAX, 0)
            } else {
                this.encoder.storeRegToRegDisp(REG_ECX, REG_EAX, 0)
            }
            return
        }
        if opcode == MirOpcode.MoNewArray {
            this.emitNewArray(instr)
            return
        }
        /* ---- 类型转换：本后端只有整数通路，浮点与整数转字符串都暂不支持 ---- */
        if opcode == MirOpcode.MoConvert {
            if instr.intValue == 0 || instr.intValue == 1 {
                this.backendError("x86 后端暂不支持浮点转换（MoConvert=" +
                                  (string)instr.intValue + "）")
            } else {
                this.backendError("x86 后端暂不支持整数转字符串（MoConvert=" +
                                  (string)instr.intValue + "）")
            }
            return
        }
        this.backendError("x86 后端暂不支持该 MIR 指令：opcode=" + (string)opcode)
    }

    /* 移位计数必须在 cl；src2 为 -1 表示强度削弱后折成了立即数 */
    loadShiftCount(instr: MirInstr) {
        if instr.src2 >= 0 {
            this.loadTo(instr.src2, REG_ECX)
        } else {
            this.encoder.movRegImm(REG_ECX, instr.intValue)
        }
    }

    /* ---------------------------------------------------------------- 调用 */

    emitCall(instr: MirInstr) {
        /* print / println 是编译器内建：翻译成一串 puts / putchar 调用 */
        if instr.symbol == "__builtin_print" || instr.symbol == "__builtin_println" {
            this.emitBuiltinPrint(instr)
            return
        }
        var total = this.emitCallArguments(instr.arguments)
        this.encoder.callSymbol(instr.symbol)
        if total > 0 {
            this.encoder.addEspImm(total)
        }
        if instr.dest >= 0 {
            this.storeFrom(instr.dest, REG_EAX)
        }
    }

    emitCallIndirect(instr: MirInstr) {
        var total = this.emitCallArguments(instr.arguments)
        this.loadTo(instr.src1, REG_EAX)
        this.encoder.callReg(REG_EAX)
        if total > 0 {
            this.encoder.addEspImm(total)
        }
        if instr.dest >= 0 {
            this.storeFrom(instr.dest, REG_EAX)
        }
    }

    /* cdecl：实参从右到左压栈，返回调用后需要清掉的字节数（实参 + 对齐填充） */
    emitCallArguments(arguments: Vector<int>): int {
        var total = this.callStackAdjust(arguments.length * 4)
        var index = arguments.length - 1
        while index >= 0 {
            this.loadTo(arguments[index], REG_EAX)
            this.encoder.pushReg(REG_EAX)
            index -= 1
        }
        return total
    }

    /* 实参区补齐到 16 字节：返回 pad + arg_bytes（用 add esp,imm 一次清栈） */
    callStackAdjust(arg_bytes: int): int {
        var pad = (16 - (arg_bytes % 16)) % 16
        if pad > 0 {
            this.encoder.subEspImm(pad)
        }
        return arg_bytes + pad
    }

    /* 内建输出：参数逐个 puts（空格分隔），println 末尾补换行。
     * 字符串在 MIR 里就是 C 字符串指针（MoConstString 生成的 .rdata 标签）。 */
    emitBuiltinPrint(instr: MirInstr) {
        var index = 0
        while index < instr.arguments.length {
            if index > 0 {
                this.emitImmediateArgCall(32, "putchar")
            }
            this.emitRegisterArgCall(instr.arguments[index], "puts")
            index += 1
        }
        if instr.symbol == "__builtin_println" {
            this.emitImmediateArgCall(10, "putchar")
        }
        if instr.dest >= 0 {
            this.encoder.movRegImm(REG_EAX, 0)
            this.storeFrom(instr.dest, REG_EAX)
        }
    }

    /* 单实参调用：实参是立即数（已经压到栈上） */
    emitImmediateArgCall(value: int, symbol: string) {
        var total = this.callStackAdjust(4)
        this.encoder.pushImm(value)
        this.encoder.callSymbol(symbol)
        this.encoder.addEspImm(total)
    }

    /* 单实参调用：实参来自 vreg 栈槽 */
    emitRegisterArgCall(argument_register: int, symbol: string) {
        var total = this.callStackAdjust(4)
        this.loadTo(argument_register, REG_EAX)
        this.encoder.pushReg(REG_EAX)
        this.encoder.callSymbol(symbol)
        this.encoder.addEspImm(total)
    }

    /* new T：calloc(1, size) 分配零初始化对象块（cdecl 逆序压栈：size 在前） */
    emitNewObject(instr: MirInstr) {
        var total = this.callStackAdjust(8)
        this.encoder.pushImm(instr.intValue)
        this.encoder.pushImm(1)
        this.encoder.callSymbol("calloc")
        this.encoder.addEspImm(total)
        this.storeFrom(instr.dest, REG_EAX)
    }

    /* new T[n]：先分配 72 字节数组对象，再 calloc(n, esz) 分配元素缓冲。
     * 字段布局与 x64 一致：kind@24 len@32 cap@40 data@48 esz@56 etag@64。 */
    emitNewArray(instr: MirInstr) {
        var object_bytes = this.callStackAdjust(8)
        this.encoder.pushImm(72)
        this.encoder.pushImm(1)
        this.encoder.callSymbol("calloc")
        this.encoder.addEspImm(object_bytes)
        this.storeFrom(instr.dest, REG_EAX)
        this.loadTo(instr.dest, REG_EAX)
        this.encoder.storeImmToRegDisp(REG_EAX, 24, 10)
        this.loadTo(instr.src1, REG_ECX)
        this.encoder.storeRegToRegDisp(REG_EAX, REG_ECX, 32)
        this.encoder.storeRegToRegDisp(REG_EAX, REG_ECX, 40)
        this.encoder.storeImmToRegDisp(REG_EAX, 56, instr.intValue)
        if instr.src2 >= 0 {
            this.loadTo(instr.src2, REG_ECX)
            this.encoder.storeRegToRegDisp(REG_EAX, REG_ECX, 64)
        } else {
            this.encoder.storeImmToRegDisp(REG_EAX, 64, 2)
        }
        /* 元素缓冲：calloc(元素个数, 元素宽度)。eax 是易失的，之后要重新取对象指针。 */
        var data_bytes = this.callStackAdjust(8)
        this.encoder.pushImm(instr.intValue)
        this.loadTo(instr.src1, REG_ECX)
        this.encoder.pushReg(REG_ECX)
        this.encoder.callSymbol("calloc")
        this.encoder.addEspImm(data_bytes)
        this.loadTo(instr.dest, REG_ECX)
        this.encoder.storeRegToRegDisp(REG_ECX, REG_EAX, 48)
    }

    /* ---------------------------------------------------------------- 数据 */

    /* 字符串常量进 .rdata：同内容去重，返回数据标签 */
    internString(text: string): string {
        if this.stringCache.has(text) {
            return this.stringCache[text]
        }
        this.dataCounter += 1
        var label = "str_" + (string)this.dataCounter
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

    /* 目标文件阶段不需要入口桩（入口由链接器/PE 头决定），返回 0 即可 */
    emitEntryStub(main_symbol: string, args_symbol: string, init_names: Vector<string>): int {
        return 0
    }

    resolveLocalLabels() {
        this.emitter.resolveLocalLabels()
    }
}

/* 比较码 → x86 条件码（有符号比较：L/LE/G/GE） */
export function compare_condition_code_x86(compare_code: int): int {
    if compare_code == MirCompareOp.McEq {
        return X86_CC_E
    }
    if compare_code == MirCompareOp.McNe {
        return X86_CC_NE
    }
    if compare_code == MirCompareOp.McLt {
        return X86_CC_L
    }
    if compare_code == MirCompareOp.McLe {
        return X86_CC_LE
    }
    if compare_code == MirCompareOp.McGt {
        return X86_CC_G
    }
    if compare_code == MirCompareOp.McGe {
        return X86_CC_GE
    }
    return X86_CC_E
}
