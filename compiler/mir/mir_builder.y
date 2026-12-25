// ============================================================================
// compiler / mir —— AST → MIR 降级
//
// 只做"结构化降级"，不做优化：
//   * 局部变量与参数直接占一个虚拟寄存器（读写就是 Move）；
//   * 控制流用标签 + 条件跳转表达（if / while / for）；
//   * 调用把实参 vreg 放进 arguments，被调符号写进 symbol；
//   * extern 函数不生成函数体，调用点直接用外部名字。
//
// 第一版覆盖：字面量、标识符、二元/一元运算、赋值、调用、return、
// if/while/for、break/continue、块。其余表达式（对象、下标、成员、闭包、
// 指针、字符串拼接）暂不支持，遇到时报 B 前缀后端错误，后续逐步补齐。
// ============================================================================

import "backend/x86" { element_shift, stack_slot_offset }
import "common" { fnv1a_text }
import "frontend" { AccessorKind, AddressOfExpr, ArgumentNode, ArrayLiteralExpr, AsExpr, AssignExpr, AstNode, BinaryExpr, BlockStmt, BoolLiteralExpr, BreakStmt, CallExpr, CastExpr, CatchClauseNode, CharacterLiteralExpr, ContinueStmt, DeferStmt, DereferenceExpr, ExprNode, ExprStmt, FieldDeclNode, FloatLiteralExpr, ForStmt, ForeachStmt, FunctionDeclNode, GlobalVarDeclNode, IdentifierExpr, IfStmt, IndexExpr, IntLiteralExpr, IsExpr, LambdaExpr, MapLiteralExpr, MemberExpr, MethodDeclNode, NewExpr, NilLiteralExpr, ParameterNode, PostfixIncDecExpr, PrefixIncDecExpr, ReturnStmt, SizeofExpr, StmtNode, StringLiteralExpr, StructLiteralExpr, SuperExpr, SwitchStmt, TernaryExpr, ThisExpr, ThrowStmt, TryStmt, TupleVarDeclStmt, UnaryExpr, UnsafeStmt, UsingStmt, VarDeclStmt, WhileStmt }
import "semantic" { ClassInfo, ClassKind, FieldInfo, MethodInfo, SemanticContext, Symbol, SymbolKind, TypeInfo, init_symbol_segment, pod_field_width, symbol_segment }

export class MirLoopLabels {
    var breakLabel: string = ""
    var continueLabel: string = ""

    init(break_label: string, continue_label: string) {
        this.breakLabel = break_label
        this.continueLabel = continue_label
    }
}

/* using 资源清理：作用域结束时对绑定的对象调 dispose()（其次 close()）。 */
export class MirCleanup {
    var target: int = -1
    var methodName: string = ""
    var ownerClass: ClassInfo

    init(target_register: int, method_name: string, owner: ClassInfo) {
        this.target = target_register
        this.methodName = method_name
        this.ownerClass = owner
    }
}

/* 一层闭包环境：闭包体里访问到"外层函数的 vreg"时，按 baseRegister 分界判断，
 * 再通过 env（envRegister）找到外层栈帧读值。 */
export class MirLambdaFrame {
    var baseRegister: int = 0
    var envRegister: int = 0
    var outerForcedSpills: Vector<int> = []
    /* 外层函数：捕获时要把被捕获的 vreg 登记成"已被使用"（死代码消除用） */
    var outerFunction: MirFunction

    init(base_register: int, env_register: int, outer_forced: Vector<int>,
         outer_function: MirFunction) {
        this.baseRegister = base_register
        this.envRegister = env_register
        this.outerForcedSpills = outer_forced
        this.outerFunction = outer_function
    }
}

export class MirBuilder {
    var context: SemanticContext
    var currentFunction: MirFunction
    var nextRegister: int = 0
    var nextLabel: int = 0
    var loops: Vector<MirLoopLabels> = []
    var errors: int = 0
    /* 本次函数体里引用到的内部函数（用于驱动做可达性分析，只编译用得到的函数） */
    var requestedSymbols: Vector<Symbol> = []
    /* 方法体内 this 的 vreg；-1 表示当前不是方法 */
    var thisRegister: int = -1
    /* 被取地址的 vreg（取址后必须留在栈槽） */
    var forcedSpills: Vector<int> = []
    /* 是否用到了 print / println（驱动据此注入对应的运行时函数） */
    var usesPrint: bool = false
    var usesPrintln: bool = false
    /* 是否用到了 Map（驱动据此注入运行时字符串哈希函数） */
    var usesMap: bool = false
    /* 匿名函数体：由外层函数降级时收集，驱动把它们一起交给后端 */
    var lambdaFunctions: Vector<MirFunction> = []
    /* 当前所在的闭包环境（支持一层嵌套；多层时取最近的一层） */
    var lambdaFrames: Vector<MirLambdaFrame> = []
    /* defer 语句栈：每进一个块压一层，离开时逆序执行。 */
    var deferStack: Vector<Vector<StmtNode>> = []
    /* using 资源清理栈：与 defer 同层次，块结束（defer 之后）逆序执行 */
    var cleanupStack: Vector<Vector<MirCleanup>> = []
    /* 异常：当前函数内 try 的 catch 标签栈（最内层在末尾）；
     * unwindLabel 是本函数的"展开出口"（直接返回 0，由调用方的检查继续展开）。 */
    var tryCatchLabels: Vector<string> = []
    var unwindLabel: string = ""
    /* 程序里是否出现过 throw / try：出现后才在每个调用点插入 pending 检查 */
    var usesExceptions: bool = false
    /* ---- ARC 记账：持有计数的局部寄存器 / 作用域起点 ---- */
    var arcOwned: Vector<int> = []
    var arcCount: int = 0
    var arcMarks: Vector<int> = []
    var arcMarkCount: int = 0
    /* 局部对象 → 析构函数符号（deinit）：引用计数归零前调用一次 */
    var deinitSymbols: Map<int, Symbol> = new Map<int, Symbol>()

    /* 方法所属的类（super 调用与静态方法需要）。 */
    var ownerClass: ClassInfo
    /* 按值返回内联值（POD 结构体 / 定长数组）时，调用方提供的返回缓冲 vreg；
     * -1 表示当前函数不按值返回内联值。 */
    var returnBufferRegister: int = -1
    /* 多返回值函数的隐藏返回缓冲形参 vreg（每槽 8 字节）；-1 表示不是多返回值函数 */
    /* 多返回值函数的隐藏返回缓冲形参 vreg（每槽 8 字节）；-1 表示不是多返回值函数 */
    var multiReturnBufferRegister: int = -1
    /* 调用点：true 表示下一条多返回值调用要把"整块返回缓冲地址"当结果交出
     * （多变量绑定用），否则只取第 1 个返回值。 */
    var multiReturnWanted: bool = false
    /* 当前函数声明的返回类型：判断"借用值要不要补 retain"必须用它，
     * 表达式自身的静态类型在泛型/any 里可能未知（rt_mem_as_string 之类）。 */
    var declaredReturnType: TypeInfo

    init(context: SemanticContext) {
        this.context = context
        this.currentFunction = nil
        this.nextRegister = 0
        this.nextLabel = 0
        this.loops = []
        this.errors = 0
        this.declaredReturnType = nil
    }

    backendError(node: AstNode, message: string) {
        this.errors += 1
        var line = 1
        var column = 1
        if node != nil && node.location != nil {
            line = node.location.line
            column = node.location.column
        }
        var path = this.context.currentSource
        this.context.bag.error(path, line, column, "B0001", message)
    }

    newLabel(prefix: string): string {
        this.nextLabel += 1
        return prefix + (string)this.nextLabel
    }

    newRegister(): int {
        var register = this.nextRegister
        this.nextRegister += 1
        return register
    }

    push(instr: MirInstr) {
        this.currentFunction.push(instr)
    }

    emitConstInt(value: int): int {
        var dest = this.newRegister()
        var instr = MirInstr.make(MirOpcode.MoConstInt)
        instr.dest = dest
        instr.intValue = value
        this.push(instr)
        return dest
    }

    /* 预留：完整 ARC 落地时在此请求 rt_obj_alloc / rt_retain / rt_release。
     * 当前 codegen 仍用 calloc 且不发射 retain，故不请求（避免把整套 ARC 运行时
     * 无谓地编进每个产物）。 */
    requestObjectAllocator() {
    }

    /* ------------------------------------------------------------ ARC（引用计数）
     * 归属约定（与 compiler/codegen.y 的 v1 实现保持一致）：
     *   * 新建值（new / 数组字面量 / 字符串字面量 / 字符串拼接 / 数值转字符串 /
     *     返回引用类型的调用）"自带一个计数"，直接交给接收方，不再额外 retain；
     *   * 其余一切值（标识符、字段、容器元素、下标读）都是"借用"，接收方 retain；
     *   * 局部变量、字段、全局变量都是"持有者"：写入 retain，覆盖前 release 旧值；
     *   * 局部变量离开作用域、函数返回时 release 自己持有的那份。
     * 失败方向是安全的：漏 release 只会泄漏，多 release 才会踩内存，所以所有
     * release 都只在"确定自己持有计数"的登记表（arcOwned）里做。 */

    isArcType(type_info: TypeInfo): bool {
        if type_info == nil {
            return false
        }
        /* 泛型实参的运行时表示是 16 字节装箱值的地址，不是对象指针 */
        if type_info.isBoxedValue {
            return false
        }
        return type_info.isReference
    }

    /* 表达式是否"自带一个计数"（接收方无需 retain，用完需 release）。 */
    ownsResult(node: ExprNode): bool {
        if node == nil {
            return false
        }
        if node is NewExpr || node is ArrayLiteralExpr || node is StringLiteralExpr {
            return true
        }
        if node is BinaryExpr {
            if (node as BinaryExpr).operatorText == "+" {
                var concat_type = this.context.nodeType(node.nodeId)
                if concat_type != nil && concat_type.isStringType() {
                    return true
                }
            }
            return false
        }
        if node is CastExpr {
            var cast_type = this.context.nodeType(node.nodeId)
            var source_type = this.context.nodeType((node as CastExpr).operand.nodeId)
            if cast_type != nil && cast_type.isStringType() &&
               (source_type == nil || !source_type.isStringType()) {
                return true
            }
            return false
        }
        if node is CallExpr {
            /* rt_mem_as_string 是"按位重新解释"的内建原语（identity cast），
             * 返回的是借用值，调用方不能当成新建值去 release。 */
            var call_node = node as CallExpr
            if call_node.callee is IdentifierExpr {
                if (call_node.callee as IdentifierExpr).name == "rt_mem_as_string" {
                    return false
                }
            }
            /* 调用返回引用类型时，被调方（或运行时容器方法）已经把计数交给调用方 */
            return this.isArcType(this.context.nodeType(node.nodeId))
        }
        return false
    }

    /* 登记一个"持有计数"的局部寄存器（同一作用域内不重复登记） */
    recordArc(register: int) {
        if register < 0 {
            return
        }
        var index = 0
        while index < this.arcCount {
            if this.arcOwned[index] == register {
                return
            }
            index += 1
        }
        if this.arcCount < this.arcOwned.length {
            this.arcOwned[this.arcCount] = register
        } else {
            this.arcOwned.push(register)
        }
        this.arcCount += 1
    }

    isArcTracked(register: int): bool {
        if register < 0 {
            return false
        }
        var index = 0
        while index < this.arcCount {
            if this.arcOwned[index] == register {
                return true
            }
            index += 1
        }
        return false
    }

    emitRetainRegister(register: int) {
        if register < 0 {
            return
        }
        var arguments: Vector<int> = []
        arguments.push(register)
        this.emitRuntimeHelper("rt_retain", arguments)
    }

    emitReleaseRegister(register: int) {
        if register < 0 {
            return
        }
        /* 析构：引用计数归零（rc == 1）前先调一次 deinit */
        if this.deinitSymbols.has(register) {
            this.emitDeinitIfLast(register, this.deinitSymbols[register])
        }
        var arguments: Vector<int> = []
        arguments.push(register)
        this.emitRuntimeHelper("rt_release", arguments)
    }

    /* 若 rc == 1（即将归零），调用该类的 deinit */
    emitDeinitIfLast(register: int, dtor: Symbol) {
        if dtor == nil || dtor.ownerClass == nil {
            return
        }
        /* nil 值没有对象头：读 [0+8] 会直接踩空指针，先判 nil 跳过 */
        var nil_end_label = this.newLabel("deinit_nil_end")
        var zero_value = this.emitConstInt(0)
        var nil_condition = this.newRegister()
        var nil_compare = MirInstr.make(MirOpcode.MoCompare)
        nil_compare.dest = nil_condition
        nil_compare.src1 = register
        nil_compare.src2 = zero_value
        nil_compare.intValue = MirCompareOp.McEq
        this.push(nil_compare)
        var nil_branch = MirInstr.make(MirOpcode.MoJumpIfNotZero)
        nil_branch.src1 = nil_condition
        nil_branch.target = nil_end_label
        this.push(nil_branch)
        var rc_dest = this.newRegister()
        var load_rc = MirInstr.make(MirOpcode.MoLoadField)
        load_rc.dest = rc_dest
        load_rc.src1 = register
        load_rc.intValue = 8
        this.push(load_rc)
        var one = this.emitConstInt(1)
        var condition = this.newRegister()
        var compare = MirInstr.make(MirOpcode.MoCompare)
        compare.dest = condition
        compare.src1 = rc_dest
        compare.src2 = one
        compare.intValue = MirCompareOp.McEq
        this.push(compare)
        var skip_label = this.newLabel("deinit_skip")
        var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
        branch.src1 = condition
        branch.target = skip_label
        this.push(branch)
        var arguments: Vector<int> = []
        arguments.push(register)
        var call = MirInstr.make(MirOpcode.MoCallMethod)
        call.dest = this.newRegister()
        call.arguments = arguments
        call.symbol = mir_method_symbol(dtor.ownerClass.packageName, dtor.ownerClass.name,
                                        "deinit")
        this.push(call)
        this.requestedSymbols.push(dtor)
        this.emitLabel(skip_label)
        this.emitLabel(nil_end_label)
    }

    /* 类（含父类）是否声明了 deinit；有就返回其符号 */
    findDestructorSymbol(type_info: TypeInfo): Symbol {
        if type_info == nil || !type_info.isClassType() || type_info.classInfo == nil {
            return nil
        }
        var methods = type_info.classInfo.findMethods("deinit")
        if methods.length == 0 {
            return nil
        }
        return methods[0].symbol
    }

    /* 释放 [from, to) 区间内登记的局部寄存器（逆序，跳过 skip） */
    releaseArcRange(from: int, to: int, skip: int) {
        var index = to - 1
        while index >= from {
            if index < this.arcCount {
                var register = this.arcOwned[index]
                if skip < 0 || register != skip {
                    this.emitReleaseRegister(register)
                }
            }
            index -= 1
        }
    }

    enterArcScope() {
        if this.arcMarkCount < this.arcMarks.length {
            this.arcMarks[this.arcMarkCount] = this.arcCount
        } else {
            this.arcMarks.push(this.arcCount)
        }
        this.arcMarkCount += 1
    }

    leaveArcScope() {
        if this.arcMarkCount <= 0 {
            return
        }
        var mark = this.arcMarks[this.arcMarkCount - 1]
        this.releaseArcRange(mark, this.arcCount, -1)
        this.arcCount = mark
        this.arcMarkCount -= 1
    }

    resetArcState() {
        this.arcCount = 0
        this.arcMarkCount = 0
        this.deinitSymbols = new Map<int, Symbol>()
    }

    /* 调用 runtime 里的普通函数（容器操作都走这里）。
     * 为什么改成"调用"而不是内联机器码：容器布局（esz 宽度、-1 空槽、
     * 倍增扩容）必须只有运行时一份实现，否则编译器内联的读写与
     * Vector/Map 的方法体迟早会脱节，自举时直接踩坏堆。 */
    emitRuntimeHelper(name: string, arguments: Vector<int>): int {
        var dest = this.newRegister()
        var call = MirInstr.make(MirOpcode.MoCall)
        call.dest = dest
        call.arguments = arguments
        var symbol = this.context.lookupRuntimeSymbol(name)
        if symbol != nil {
            call.symbol = mir_function_symbol_of(symbol)
            this.requestedSymbols.push(symbol)
        } else {
            call.symbol = "_YI_F_" + name
        }
        this.push(call)
        return dest
    }

    /* 把 tag 作为常量实参加进实参表（运行时按 tag 决定装箱/拆箱方式）。 */
    appendTagArgument(arguments: Vector<int>, tag: int) {
        arguments.push(this.emitConstInt(tag))
    }

    emitConstFloat(value: float64): int {
        var dest = this.newRegister()
        var instr = MirInstr.make(MirOpcode.MoConstFloat)
        instr.dest = dest
        instr.floatValue = value
        this.push(instr)
        /* 浮点值统一留在栈槽（通用寄存器分配池只处理整数） */
        this.forcedSpills.push(dest)
        return dest
    }

    emitConstString(value: string): int {
        var dest = this.newRegister()
        var instr = MirInstr.make(MirOpcode.MoConstString)
        instr.dest = dest
        instr.textValue = value
        instr.dataLabel = "str" + (string)this.nextRegister + "_" + (string)this.nextLabel
        this.push(instr)
        return dest
    }

    emitBinary(opcode: int, left: int, right: int): int {
        var dest = this.newRegister()
        var instr = MirInstr.make(opcode)
        instr.dest = dest
        instr.src1 = left
        instr.src2 = right
        this.push(instr)
        return dest
    }

    emitUnary(opcode: int, value: int): int {
        var dest = this.newRegister()
        var instr = MirInstr.make(opcode)
        instr.dest = dest
        instr.src1 = value
        this.push(instr)
        return dest
    }

    /* ---------------------------------------------------------------- 方法 */

    /* 构造/实例方法：this 作为隐式第 0 个形参（Win64 的第 1 个实参寄存器）。 */
    buildMethod(class_info: ClassInfo, method_info: MethodInfo): MirFunction {
        this.requestObjectAllocator()
        var declaration = method_info.declaration
        var method_decl: MethodDeclNode = nil
        if declaration != nil && declaration is MethodDeclNode {
            method_decl = declaration as MethodDeclNode
        }
        var accessor_name = method_info.name
        if method_info.accessorKind == AccessorKind.AkGetter {
            accessor_name = method_info.name + "$get"
        } else if method_info.accessorKind == AccessorKind.AkSetter {
            accessor_name = method_info.name + "$set"
        }
        var symbol_name = mir_method_symbol(class_info.packageName, class_info.name, accessor_name)
        var mir = new MirFunction(symbol_name)
        this.ownerClass = class_info
        mir.symbolName = symbol_name
        mir.packageName = class_info.packageName
        mir.sourcePath = class_info.sourcePath
        mir.isMethod = true
        mir.ownerClassName = class_info.name
        if method_info.symbol.type != nil && method_info.symbol.type.returnType != nil {
            mir.returnTypeName = method_info.symbol.type.returnType.name
            this.declaredReturnType = method_info.symbol.type.returnType
        } else {
            this.declaredReturnType = nil
        }
        this.currentFunction = mir
        this.nextRegister = 0
        this.nextLabel = 0
        this.loops = []
        this.requestedSymbols = []
        this.tryCatchLabels = []
        this.unwindLabel = this.newLabel("unwind")
        this.resetArcState()
        this.returnBufferRegister = -1
        this.multiReturnBufferRegister = -1
        var this_register = -1
        /* 静态方法没有隐含 this：形参从第 0 个实参寄存器开始 */
        if !method_info.isStatic {
            this_register = this.newRegister()
            mir.parameters.push(this_register)
            mir.thisRegister = this_register
            this.thisRegister = this_register
        }
        if method_decl != nil {
            for parameter in method_decl.parameters {
                var register = this.newRegister()
                mir.parameters.push(register)
                var parameter_symbol = this.context.nodeSymbol(parameter.nodeId)
                if parameter_symbol != nil {
                    parameter_symbol.mirRegister = register
                }
                var parameter_kind = this.context.nodeType(parameter.nodeId)
                if parameter_kind != nil && parameter_kind.isFloat() {
                    this.forcedSpills.push(register)
                }
                this.copyInlineParameter(register, parameter_kind, parameter_symbol)
            }
            /* 返回缓冲形参排在全部声明形参之后 */
            this.returnBufferRegister = this.beginReturnBufferParameter(mir,
                                         this.symbolReturnType(method_info.symbol))
            /* 多返回值函数：紧随其后再加一个隐藏返回缓冲形参 */
            this.multiReturnBufferRegister = this.beginMultiReturnBufferParameter(mir,
                                               method_info.symbol)
            this.lowerBlock(method_decl.body)
        }
        this.emitLabel(this.unwindLabel)
        var ret = MirInstr.make(MirOpcode.MoReturn)
        ret.src1 = -1
        this.push(ret)
        mir.registerCount = this.nextRegister
        mir.forcedSpills = this.forcedSpills
        this.thisRegister = -1
        return mir
    }

    /* 字段初始化器：在 new 分配之后、构造函数体之前，按声明顺序
     * （父类字段在前）把每个带初始值的字段求值并存入。
     * 旧实现只处理整数字面量，[] / new / 字符串等初始值被直接丢弃，
     * 导致字段留空（nil），自举后读这些字段必定崩溃。 */
    emitFieldDefaults(class_info: ClassInfo, object_register: int) {
        var all_fields = class_info.collectInstanceFields()
        for field in all_fields {
            var field_decl = field.declaration
            if field_decl == nil || !(field_decl is FieldDeclNode) {
                continue
            }
            var typed_field = field_decl as FieldDeclNode
            if typed_field.initializer == nil {
                continue
            }
            var value_register = this.lowerExpression(typed_field.initializer)
            var store = MirInstr.make(MirOpcode.MoStoreField)
            store.src1 = object_register
            store.src2 = value_register
            store.intValue = field.offset
            this.push(store)
        }
    }

    /* ---------------------------------------------------------------- 函数 */

    buildFunction(symbol: Symbol, declaration: FunctionDeclNode): MirFunction {
        this.requestObjectAllocator()
        var symbol_name = mir_function_symbol_of(symbol)
        /* 模块级 init（非方法）：同包多文件同名 init 必须用文件唯一符号，
         * 否则多个 init 共用 _YI_F_init，链接时只保留一个，其余文件的全局
         * （如编码器寄存器常量）永远是默认 0。 */
        if symbol.name == "init" {
            symbol_name = mir_init_symbol_of(symbol)
        }
        var mir = new MirFunction(symbol_name)
        mir.symbolName = symbol_name
        mir.packageName = symbol.packageName
        mir.sourcePath = symbol.sourcePath
        mir.isExtern = declaration.isExtern
        if declaration.isExtern {
            mir.externalName = declaration.name
            return mir
        }
        if symbol.type != nil && symbol.type.returnType != nil {
            mir.returnTypeName = symbol.type.returnType.name
            this.declaredReturnType = symbol.type.returnType
        } else {
            this.declaredReturnType = nil
        }
        this.currentFunction = mir
        this.nextRegister = 0
        this.nextLabel = 0
        this.loops = []
        this.requestedSymbols = []
        this.forcedSpills = []
        this.tryCatchLabels = []
        this.unwindLabel = this.newLabel("unwind")
        this.resetArcState()
        this.returnBufferRegister = -1
        this.multiReturnBufferRegister = -1
        /* 形参占 vreg */
        for parameter in declaration.parameters {
            var register = this.newRegister()
            mir.parameters.push(register)
            var parameter_symbol = this.context.nodeSymbol(parameter.nodeId)
            if parameter_symbol != nil {
                parameter_symbol.mirRegister = register
            }
            var parameter_kind = this.context.nodeType(parameter.nodeId)
            if parameter_kind != nil && parameter_kind.isFloat() {
                this.forcedSpills.push(register)
            }
            this.copyInlineParameter(register, parameter_kind, parameter_symbol)
        }
        /* 按值返回内联值时，隐含的返回缓冲形参排在全部声明形参之后
         * （调用点也把缓冲追加在实参表末尾，两侧顺序一致）。 */
        this.returnBufferRegister = this.beginReturnBufferParameter(mir,
                                     this.symbolReturnType(symbol))
        /* 多返回值函数：隐藏返回缓冲形参（每槽 8 字节） */
        this.multiReturnBufferRegister = this.beginMultiReturnBufferParameter(mir, symbol)
        this.lowerBlock(declaration.body)
        /* 兜底返回：void 函数返回 0，非 void 函数返回 0（语义阶段已保证有 return）。
         * 异常展开也跳到这里（unwind 标签）。 */
        this.emitLabel(this.unwindLabel)
        if symbol.name == "main" && symbol.packageName.length == 0 {
            this.emitUncaughtHandler()
        }
        var ret = MirInstr.make(MirOpcode.MoReturn)
        ret.src1 = -1
        this.push(ret)
        mir.registerCount = this.nextRegister
        mir.forcedSpills = this.forcedSpills
        return mir
    }

    /* main 的展开出口：还有待处理异常就是"未捕获"，打印并退出 */
    emitUncaughtHandler() {
        var handler_symbol = this.context.lookupRuntimeSymbol("rt_exc_uncaught")
        if handler_symbol == nil {
            return
        }
        var pending = this.loadRuntimeGlobal("g_exc_pending")
        var zero = this.emitConstInt(0)
        var condition = this.newRegister()
        var compare = MirInstr.make(MirOpcode.MoCompare)
        compare.dest = condition
        compare.src1 = pending
        compare.src2 = zero
        compare.intValue = MirCompareOp.McNe
        this.push(compare)
        var skip_label = this.newLabel("no_uncaught")
        var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
        branch.src1 = condition
        branch.target = skip_label
        this.push(branch)
        var exc_value = this.loadRuntimeGlobal("g_exc_val")
        /* 先清 pending 再调打印：打印过程中会分配字符串，若 pending 仍是 1，
         * 运行时函数里的调用点检查会立刻返回 0（连 rt_obj_alloc 都会"空手而归"）。 */
        var cleared = this.emitConstInt(0)
        this.storeRuntimeGlobal("g_exc_pending", cleared)
        var call_arguments: Vector<int> = []
        call_arguments.push(exc_value)
        var call = MirInstr.make(MirOpcode.MoCall)
        call.dest = this.newRegister()
        call.arguments = call_arguments
        call.symbol = mir_function_symbol_of(handler_symbol)
        this.push(call)
        this.requestedSymbols.push(handler_symbol)
        this.emitLabel(skip_label)
    }

    /* ---------------------------------------------------------------- 全局初值 */

    /* 全局变量的运行期初值（new / 数组字面量 / 字符串 / 函数调用）：拼成一个
     * 隐式初始化函数，由入口桩在 main 与各模块 init() 之前调用。
     * 不这么做的话，非字面量初值的全局（全局 Map / Vector / 字符串）在产物里
     * 恒为 nil，一读就崩。 */
    buildGlobalInitializers(globals: Vector<Symbol>): MirFunction {
        var mir = new MirFunction("_YI_F_global_init")
        mir.symbolName = "_YI_F_global_init"
        mir.packageName = ""
        mir.sourcePath = ""
        this.currentFunction = mir
        this.nextRegister = 0
        this.nextLabel = 0
        this.loops = []
        this.requestedSymbols = []
        this.forcedSpills = []
        this.resetArcState()
        for symbol in globals {
            var declaration = symbol.declaration
            if declaration == nil || !(declaration is GlobalVarDeclNode) {
                continue
            }
            var initializer = (declaration as GlobalVarDeclNode).initializer
            if initializer == nil {
                continue
            }
            this.context.currentSource = symbol.sourcePath
            this.context.currentPackage = symbol.packageName
            var value = this.lowerExpression(initializer)
            /* 全局变量是持有者：借用的右值补一次计数，新建值直接接管 */
            if this.isArcType(symbol.type) && !this.ownsResult(initializer) {
                this.emitRetainRegister(value)
            }
            var store = MirInstr.make(MirOpcode.MoStoreGlobal)
            store.src1 = value
            store.symbol = symbol.qualifiedName
            this.push(store)
        }
        var ret = MirInstr.make(MirOpcode.MoReturn)
        ret.src1 = -1
        this.push(ret)
        mir.registerCount = this.nextRegister
        mir.forcedSpills = this.forcedSpills
        return mir
    }

    /* ---------------------------------------------------------------- 语句 */

    lowerBlock(block: BlockStmt) {
        if block == nil {
            return
        }
        this.enterArcScope()
        this.deferStack.push([])
        this.cleanupStack.push([])
        for statement in block.statements {
            this.lowerStatement(statement)
        }
        /* 离开作用域：先逆序执行 defer（LIFO），再做 using 资源清理，
         * 最后逆序释放本块内登记的引用计数局部变量。break/continue/return 跳出去
         * 的路径不会执行到这里（那几条路径上的引用留给函数退出统一释放），
         * 所以最坏情况只是延迟回收，不会提前释放。 */
        this.runPendingDefers()
        this.runPendingCleanups()
        if this.deferStack.length > 0 {
            this.deferStack.remove(this.deferStack.length - 1)
        }
        if this.cleanupStack.length > 0 {
            this.cleanupStack.remove(this.cleanupStack.length - 1)
        }
        this.leaveArcScope()
    }

    /* 执行并清空当前块的 using 清理（后进先出）。 */
    runPendingCleanups() {
        if this.cleanupStack.length == 0 {
            return
        }
        var pending = this.cleanupStack[this.cleanupStack.length - 1]
        var index = pending.length - 1
        while index >= 0 {
            this.emitCleanup(pending[index])
            index -= 1
        }
    }

    /* 对 using 绑定的对象调用 dispose()（没有就 close()）。 */
    emitCleanup(cleanup: MirCleanup) {
        if cleanup == nil || cleanup.target < 0 || cleanup.ownerClass == nil {
            return
        }
        var arguments: Vector<int> = []
        arguments.push(cleanup.target)
        var call = MirInstr.make(MirOpcode.MoCallMethod)
        call.dest = this.newRegister()
        call.arguments = arguments
        call.symbol = mir_method_symbol(cleanup.ownerClass.packageName,
                                        cleanup.ownerClass.name, cleanup.methodName)
        this.push(call)
        var methods = cleanup.ownerClass.findMethods(cleanup.methodName)
        if methods.length > 0 {
            this.requestedSymbols.push(methods[0].symbol)
        }
    }

    /* ---------------------------------------------------------------- 异常 */

    /* 读一个运行时全局（g_exc_pending / g_exc_val） */
    loadRuntimeGlobal(name: string): int {
        var symbol = this.context.lookupRuntimeSymbol(name)
        if symbol == nil {
            return this.emitConstInt(0)
        }
        var dest = this.newRegister()
        var load = MirInstr.make(MirOpcode.MoLoadGlobal)
        load.dest = dest
        load.symbol = symbol.qualifiedName
        this.push(load)
        return dest
    }

    storeRuntimeGlobal(name: string, value: int) {
        var symbol = this.context.lookupRuntimeSymbol(name)
        if symbol == nil {
            return
        }
        var store = MirInstr.make(MirOpcode.MoStoreGlobal)
        store.src1 = value
        store.symbol = symbol.qualifiedName
        this.push(store)
    }

    /* 每个调用点之后：有待处理异常就展开（本函数的 try 优先，否则直接返回）。
     * 这样异常沿调用栈逐层"返回式"展开，不需要 setjmp/longjmp。 */
    emitExceptionCheck() {
        if !this.usesExceptions {
            return
        }
        var pending = this.loadRuntimeGlobal("g_exc_pending")
        var zero = this.emitConstInt(0)
        var condition = this.newRegister()
        var compare = MirInstr.make(MirOpcode.MoCompare)
        compare.dest = condition
        compare.src1 = pending
        compare.src2 = zero
        compare.intValue = MirCompareOp.McNe
        this.push(compare)
        var target = this.unwindLabel
        if this.tryCatchLabels.length > 0 {
            target = this.tryCatchLabels[this.tryCatchLabels.length - 1]
        }
        var branch = MirInstr.make(MirOpcode.MoJumpIfNotZero)
        branch.src1 = condition
        branch.target = target
        this.push(branch)
    }

    /* 当前应该跳到哪个"异常出口"：try 内 → catch 标签，否则函数展开出口 */
    currentExceptionTarget(): string {
        if this.tryCatchLabels.length > 0 {
            return this.tryCatchLabels[this.tryCatchLabels.length - 1]
        }
        return this.unwindLabel
    }

    /* 绑定一个 catch 形参：把异常对象写进它的 vreg */
    bindCatchVariable(clause: CatchClauseNode, exc: int) {
        var symbol = this.context.nodeSymbol(clause.nodeId)
        if symbol == nil {
            return
        }
        var register = this.newRegister()
        symbol.mirRegister = register
        var move = MirInstr.make(MirOpcode.MoMove)
        move.dest = register
        move.src1 = exc
        this.push(move)
    }

    lowerThrow(statement: ThrowStmt) {
        var value = this.lowerExpression(statement.value)
        this.usesExceptions = true
        this.storeRuntimeGlobal("g_exc_val", value)
        var one = this.emitConstInt(1)
        this.storeRuntimeGlobal("g_exc_pending", one)
        var jump = MirInstr.make(MirOpcode.MoJump)
        jump.target = this.currentExceptionTarget()
        this.push(jump)
    }

    /* try { A } catch (e: T) { B } ... finally { C }
     * 结构：正常路径直接跳到 finally；异常路径跳到 catch 分派，
     * 逐个 catch 用类型判定筛选，都不命中就保持 pending 继续向外展开。 */
    lowerTry(statement: TryStmt) {
        this.usesExceptions = true
        var catch_label = this.newLabel("try_catch")
        var finally_label = this.newLabel("try_finally")
        var end_label = this.newLabel("try_end")
        var zero = this.emitConstInt(0)
        this.storeRuntimeGlobal("g_exc_pending", zero)
        this.tryCatchLabels.push(catch_label)
        this.lowerBlock(statement.tryBody)
        this.tryCatchLabels.remove(this.tryCatchLabels.length - 1)
        var jump_finally = MirInstr.make(MirOpcode.MoJump)
        jump_finally.target = finally_label
        this.push(jump_finally)
        this.emitLabel(catch_label)
        var clause_index = 0
        while clause_index < statement.catches.length {
            var clause = statement.catches[clause_index]
            var next_clause = this.newLabel("try_next_catch")
            if clause.errorType != nil {
                var exc_value = this.loadRuntimeGlobal("g_exc_val")
                var target_class = this.context.nodeClass(clause.nodeId)
                var matched = -1
                if target_class != nil {
                    var probe = MirInstr.make(MirOpcode.MoIsInstance)
                    probe.dest = this.newRegister()
                    probe.src1 = exc_value
                    probe.intValue = fnv1a_text(target_class.qualifiedName)
                    this.push(probe)
                    matched = probe.dest
                }
                if matched < 0 {
                    /* 类型信息缺失：按不匹配处理，交给后面的 catch */
                    var skip_untyped = MirInstr.make(MirOpcode.MoJump)
                    skip_untyped.target = next_clause
                    this.push(skip_untyped)
                } else {
                    var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
                    branch.src1 = matched
                    branch.target = next_clause
                    this.push(branch)
                }
            }
            var handled = this.emitConstInt(0)
            this.storeRuntimeGlobal("g_exc_pending", handled)
            if clause.variableName.length > 0 {
                this.bindCatchVariable(clause, this.loadRuntimeGlobal("g_exc_val"))
            }
            this.lowerBlock(clause.body)
            var leave_catch = MirInstr.make(MirOpcode.MoJump)
            leave_catch.target = finally_label
            this.push(leave_catch)
            this.emitLabel(next_clause)
            clause_index += 1
        }
        /* 没有 catch 命中：保持 pending，继续向外展开 */
        var unhandled = MirInstr.make(MirOpcode.MoJump)
        unhandled.target = this.unwindLabel
        this.push(unhandled)
        this.emitLabel(finally_label)
        if statement.finallyBody != nil {
            this.lowerBlock(statement.finallyBody)
        }
        this.emitLabel(end_label)
    }

    /* 根据局部变量的类型决定 using 的清理方法名；没有可调用的清理方法返回 nil。 */
    makeCleanup(symbol: Symbol): MirCleanup {
        if symbol == nil || symbol.type == nil || !symbol.type.isClassType() ||
           symbol.type.classInfo == nil {
            return nil
        }
        var class_info = symbol.type.classInfo
        if class_info.findMethods("dispose").length > 0 {
            return new MirCleanup(symbol.mirRegister, "dispose", class_info)
        }
        if class_info.findMethods("close").length > 0 {
            return new MirCleanup(symbol.mirRegister, "close", class_info)
        }
        return nil
    }

    /* 执行并清空当前块的 defer 列表（后进先出）。 */
    runPendingDefers() {
        if this.deferStack.length == 0 {
            return
        }
        var pending = this.deferStack[this.deferStack.length - 1]
        var index = pending.length - 1
        while index >= 0 {
            this.lowerStatement(pending[index])
            index -= 1
        }
    }

    lowerStatement(statement: StmtNode) {
        if statement == nil {
            return
        }
        if statement is VarDeclStmt {
            this.lowerVarDeclaration(statement as VarDeclStmt)
            return
        }
        if statement is ExprStmt {
            this.lowerExpression((statement as ExprStmt).expression)
            return
        }
        if statement is BlockStmt {
            this.lowerBlock(statement as BlockStmt)
            return
        }
        if statement is IfStmt {
            this.lowerIf(statement as IfStmt)
            return
        }
        if statement is WhileStmt {
            this.lowerWhile(statement as WhileStmt)
            return
        }
        if statement is ForStmt {
            this.lowerFor(statement as ForStmt)
            return
        }
        if statement is ForeachStmt {
            this.lowerForeach(statement as ForeachStmt)
            return
        }
        if statement is ReturnStmt {
            this.lowerReturn(statement as ReturnStmt)
            return
        }
        if statement is BreakStmt {
            if this.loops.length > 0 {
                var jump_break = MirInstr.make(MirOpcode.MoJump)
                jump_break.target = this.loops[this.loops.length - 1].breakLabel
                this.push(jump_break)
            }
            return
        }
        if statement is ContinueStmt {
            if this.loops.length > 0 {
                var jump_continue = MirInstr.make(MirOpcode.MoJump)
                jump_continue.target = this.loops[this.loops.length - 1].continueLabel
                this.push(jump_continue)
            }
            return
        }
        if statement is SwitchStmt {
            this.lowerSwitch(statement as SwitchStmt)
            return
        }
        if statement is TupleVarDeclStmt {
            this.lowerTupleDeclaration(statement as TupleVarDeclStmt)
            return
        }
        if statement is UnsafeStmt {
            /* unsafe 只做语法分组：当前不做额外检查 */
            this.lowerBlock((statement as UnsafeStmt).body)
            return
        }
        if statement is UsingStmt {
            /* using r = expr  + 块：先声明资源，再执行块体。
             * 离开块时 defer 与 ARC 作用域释放会处理清理。 */
            var using_statement = statement as UsingStmt
            var cleanup: MirCleanup = nil
            if using_statement.declaration != nil {
                this.lowerVarDeclaration(using_statement.declaration)
                var using_symbol = this.context.nodeSymbol(using_statement.declaration.nodeId)
                cleanup = this.makeCleanup(using_symbol)
            }
            if using_statement.body != nil {
                this.lowerBlock(using_statement.body)
                /* `using r = e { ... }`：块结束即清理 */
                this.emitCleanup(cleanup)
            } else if cleanup != nil && this.cleanupStack.length > 0 {
                /* `using r = e`：等同 defer，所在块结束时清理 */
                this.cleanupStack[this.cleanupStack.length - 1].push(cleanup)
            }
            return
        }
        if statement is DeferStmt {
            /* 登记到当前块的 defer 列表，块结束时逆序执行 */
            if this.deferStack.length > 0 {
                this.deferStack[this.deferStack.length - 1].push((statement as DeferStmt).body)
            }
            return
        }
        if statement is ThrowStmt {
            this.lowerThrow(statement as ThrowStmt)
            return
        }
        if statement is TryStmt {
            this.lowerTry(statement as TryStmt)
            return
        }
        this.backendError(statement, "MIR 暂不支持该语句：" + statement.describe())
    }

    /* 定长数组 T[N]：内部按紧凑缓冲存放（元素宽度 esz、无装箱） */
    isInlineArrayType(type_info: TypeInfo): bool {
        return type_info != nil && type_info.isNativeArray() && type_info.fixedLength >= 0
    }

    /* 把一个 vreg 标记成"聚合值"：它的值是帧内 N 字节内联缓冲的地址。
     * 定长数组与 POD 结构体的局部变量走这条路径（没有对象头、不参与 ARC）。 */
    markWide(register: int, bytes: int) {
        if this.currentFunction == nil {
            return
        }
        var size = bytes
        if size < 8 {
            size = 8
        }
        this.currentFunction.wideRegisters.push(register)
        this.currentFunction.wideSizes.push(size)
    }

    /* 定长数组 T[N] 占用的字节数（内联、无对象头）。 */
    inlineArrayBytes(type_info: TypeInfo): int {
        var bytes = type_info.fixedLength * native_element_size(type_info.elementType)
        if bytes < 1 {
            bytes = 1
        }
        return bytes
    }

    /* POD 结构体（值或指向它的指针）→ ClassInfo；不是 POD 结构体返回 nil。 */
    podStructOf(type_info: TypeInfo): ClassInfo {
        if type_info == nil {
            return nil
        }
        var target = type_info
        if target.isPointer() {
            if target.elementType == nil {
                return nil
            }
            target = target.elementType
        }
        if !target.isClassType() || target.classInfo == nil {
            return nil
        }
        if target.classInfo.isPodStruct() {
            return target.classInfo
        }
        return nil
    }

    /* 该类型的值是否"内联在栈槽里"（定长数组 / POD 结构体） */
    isInlineValueType(type_info: TypeInfo): bool {
        if this.isInlineArrayType(type_info) {
            return true
        }
        return this.podStructOf(type_info) != nil && !type_info.isPointer()
    }

    /* 内联值类型的字节数（定长数组 N*sizeof(T)，POD 结构体 sizeof） */
    inlineValueBytes(type_info: TypeInfo): int {
        if this.isInlineArrayType(type_info) {
            return this.inlineArrayBytes(type_info)
        }
        var struct_info = this.podStructOf(type_info)
        if struct_info != nil && struct_info.objectSize > 0 {
            return struct_info.objectSize
        }
        return 8
    }

    /* POD 结构体字段读到 dest：地址 = base + offset，按字段真实宽度读。
     * 浮点字段必须留在栈槽（后端用 SSE 按槽读写）。
     * 定长数组字段是内联的：它的"值"就是字段地址本身，不读内存。 */
    emitPodFieldLoad(dest: int, base: int, field: FieldInfo) {
        if this.isInlineArrayType(field.type) {
            var array_address = this.emitBinary(MirOpcode.MoAdd, base,
                                                this.emitConstInt(field.offset))
            var address_move = MirInstr.make(MirOpcode.MoMove)
            address_move.dest = dest
            address_move.src1 = array_address
            this.push(address_move)
            return
        }
        var width = pod_field_width(field.type)
        var is_float = field.type != nil && field.type.isFloat()
        var load = MirInstr.make(MirOpcode.MoLoadField)
        load.dest = dest
        load.src1 = base
        load.intValue = field.offset
        load.elementWidth = width
        load.isFloatField = is_float
        this.push(load)
        if is_float {
            this.forcedSpills.push(dest)
        }
    }

    /* 定长数组字段写入：字段地址 = 结构体基址 + 偏移。
     * 字面量逐元素写，其它情况（同类型数组值）整体按字节拷贝。 */
    emitPodArrayFieldStore(base: int, field: FieldInfo, value: int,
                           value_expr: ExprNode) {
        var field_base = this.emitBinary(MirOpcode.MoAdd, base, this.emitConstInt(field.offset))
        if value_expr != nil && value_expr is ArrayLiteralExpr {
            var element_index = 0
            for element in (value_expr as ArrayLiteralExpr).elements {
                var element_value = this.lowerExpression(element)
                this.lowerPointerIndex(0, field_base, this.emitConstInt(element_index),
                                       field.type.elementType, true, element_value)
                element_index += 1
            }
            return
        }
        var copy = MirInstr.make(MirOpcode.MoCopyBytes)
        copy.src1 = field_base
        copy.src2 = value
        copy.intValue = pod_field_width(field.type)
        this.push(copy)
    }

    /* POD 结构体字段写入：地址 = base + offset，按字段真实宽度写 */
    emitPodFieldStore(base: int, field: FieldInfo, value: int) {
        var width = pod_field_width(field.type)
        var is_float = field.type != nil && field.type.isFloat()
        var store = MirInstr.make(MirOpcode.MoStoreField)
        store.src1 = base
        store.src2 = value
        store.intValue = field.offset
        store.elementWidth = width
        store.isFloatField = is_float
        this.push(store)
    }

    /* -------------------------------------------------- 内联值的按值传递
     * POD 结构体与定长数组是值类型，但它们的"值"只是一块内联缓冲的地址。
     * 按值传参/返回必须换成真正的字节拷贝：
     *   * 形参：被调方在入口把实参指向的内容拷到自己的栈槽，写入形参不再改到实参；
     *   * 返回值：缓冲区由**调用方**提供（隐含第 0 个实参，方法在 this 之后），
     *     被调方整块拷进去并把这个地址当返回值，返回值不会指向已销毁的栈帧。 */

    /* 被调方：为"按值返回内联值"的函数/方法追加隐含的返回缓冲形参。 */
    beginReturnBufferParameter(mir: MirFunction, return_type: TypeInfo): int {
        if return_type == nil || !this.isInlineValueType(return_type) {
            return -1
        }
        var register = this.newRegister()
        mir.parameters.push(register)
        return register
    }

    /* 被调方：为多返回值函数追加隐藏的返回缓冲形参（槽数 = 返回值个数，每槽 8 字节）。 */
    beginMultiReturnBufferParameter(mir: MirFunction, symbol: Symbol): int {
        if symbol == nil || symbol.type == nil || !symbol.type.isMultiReturn() {
            return -1
        }
        var register = this.newRegister()
        mir.parameters.push(register)
        return register
    }

    /* 调用方：分配返回缓冲并追加到实参表末尾（被调方的隐含返回缓冲形参也在末尾，
     * 两侧顺序一致）。返回缓冲的 vreg（-1 表示不需要）。 */
    attachInlineReturnBuffer(argument_list: Vector<int>, return_type: TypeInfo): int {
        if return_type == nil || !this.isInlineValueType(return_type) {
            return -1
        }
        var bytes = this.inlineValueBytes(return_type)
        var buffer = this.newRegister()
        this.markWide(buffer, bytes)
        var clear = MirInstr.make(MirOpcode.MoZeroBytes)
        clear.src1 = buffer
        clear.intValue = bytes
        this.push(clear)
        argument_list.push(buffer)
        return buffer
    }

    /* 符号的返回类型（函数/方法统一入口）。 */
    symbolReturnType(symbol: Symbol): TypeInfo {
        if symbol == nil || symbol.type == nil {
            return nil
        }
        return symbol.type.returnType
    }

    /* 右值是"多返回值函数调用"时返回被调函数符号，否则 nil。 */
    multiReturnCallee(initializer: ExprNode): Symbol {
        if initializer == nil || !(initializer is CallExpr) {
            return nil
        }
        var call = initializer as CallExpr
        var symbol = this.context.nodeSymbol(call.callee.nodeId)
        if symbol == nil || symbol.type == nil || !symbol.type.isMultiReturn() {
            return nil
        }
        return symbol
    }

    /* 被调方：形参若为内联值类型，就在入口从实参地址整块拷到自己的栈槽，
     * 之后函数体只读写这份副本（与 C 的按值传参一致）。 */
    copyInlineParameter(parameter_register: int, parameter_type: TypeInfo,
                        parameter_symbol: Symbol) {
        if parameter_type == nil || !this.isInlineValueType(parameter_type) {
            return
        }
        var bytes = this.inlineValueBytes(parameter_type)
        var local_register = this.newRegister()
        this.markWide(local_register, bytes)
        var copy = MirInstr.make(MirOpcode.MoCopyBytes)
        copy.src1 = local_register
        copy.src2 = parameter_register
        copy.intValue = bytes
        this.push(copy)
        if parameter_symbol != nil {
            parameter_symbol.mirRegister = local_register
        }
    }

    lowerVarDeclaration(statement: VarDeclStmt) {
        var symbol = this.context.nodeSymbol(statement.nodeId)
        var register = this.newRegister()
        if symbol != nil {
            symbol.mirRegister = register
        }
        /* 浮点变量必须留在栈槽：浮点运算从槽里读，通用寄存器只处理整数。
         * 变量类型优先取语句节点上的类型，取不到时退回符号自身的类型
         * （`var f: float64 = *p` 这类初始化表达式与声明类型不同的情况）。 */
        var variable_type = this.context.nodeType(statement.nodeId)
        if variable_type == nil && symbol != nil {
            variable_type = symbol.type
        }
        var type_is_float = variable_type != nil && variable_type.isFloat()
        if !type_is_float && symbol != nil && symbol.type != nil && symbol.type.isFloat() {
            type_is_float = true
        }
        if type_is_float {
            this.forcedSpills.push(register)
        }
        /* POD 结构体局部变量：栈上内联 sizeof(Struct) 字节（无对象头、无 ARC） */
        if this.isInlineValueType(variable_type) && !this.isInlineArrayType(variable_type) {
            var struct_bytes = this.inlineValueBytes(variable_type)
            this.markWide(register, struct_bytes)
            var clear_struct = MirInstr.make(MirOpcode.MoZeroBytes)
            clear_struct.src1 = register
            clear_struct.intValue = struct_bytes
            this.push(clear_struct)
            if statement.initializer != nil {
                var struct_value = this.lowerExpression(statement.initializer)
                var copy_struct = MirInstr.make(MirOpcode.MoCopyBytes)
                copy_struct.src1 = register
                copy_struct.src2 = struct_value
                copy_struct.intValue = struct_bytes
                this.push(copy_struct)
            }
            return
        }
        /* 定长数组 T[N]：栈上内联 N*sizeof(T) 字节（无对象头），
         * 声明即清零；有字面量初值时逐元素写入；有同类型初值时整体拷贝。 */
        if this.isInlineArrayType(variable_type) {
            var array_bytes = this.inlineArrayBytes(variable_type)
            this.markWide(register, array_bytes)
            var clear_array = MirInstr.make(MirOpcode.MoZeroBytes)
            clear_array.src1 = register
            clear_array.intValue = array_bytes
            this.push(clear_array)
            var array_initializer = statement.initializer
            if array_initializer != nil && array_initializer is ArrayLiteralExpr {
                var array_literal = array_initializer as ArrayLiteralExpr
                var element_index = 0
                for element in array_literal.elements {
                    var element_value = this.lowerExpression(element)
                    this.lowerPointerIndex(0, register, this.emitConstInt(element_index),
                                           variable_type.elementType, true, element_value)
                    element_index += 1
                }
            } else if array_initializer != nil {
                /* 定长数组是值类型：初始化即整体拷贝 */
                var array_source = this.lowerExpression(array_initializer)
                var copy_array = MirInstr.make(MirOpcode.MoCopyBytes)
                copy_array.src1 = register
                copy_array.src2 = array_source
                copy_array.intValue = array_bytes
                this.push(copy_array)
            }
            return
        }
        if statement.initializer != nil {
            var value = this.lowerExpression(statement.initializer)
            var move = MirInstr.make(MirOpcode.MoMove)
            move.dest = register
            move.src1 = value
            this.push(move)
            /* 局部变量是持有者：借用的右值要补一次计数；新建值直接接管它的计数。
             * 登记后由作用域退出统一释放。 */
            if this.isArcType(variable_type) {
                if !this.ownsResult(statement.initializer) {
                    this.emitRetainRegister(register)
                }
                this.recordArc(register)
                var dtor_symbol = this.findDestructorSymbol(variable_type)
                if dtor_symbol != nil {
                    this.deinitSymbols.set(register, dtor_symbol)
                }
            }
            return
        }
        /* 无初始化：写入 0，保证栈槽内容确定 */
        var zero = this.emitConstInt(0)
        var move_zero = MirInstr.make(MirOpcode.MoMove)
        move_zero.dest = register
        move_zero.src1 = zero
        this.push(move_zero)
    }

    lowerIf(statement: IfStmt) {
        var else_label = this.newLabel("else")
        var end_label = this.newLabel("endif")
        var condition = this.lowerExpression(statement.condition)
        var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
        branch.src1 = condition
        branch.target = else_label
        this.push(branch)
        this.lowerBlock(statement.thenBranch)
        var jump_end = MirInstr.make(MirOpcode.MoJump)
        jump_end.target = end_label
        this.push(jump_end)
        this.emitLabel(else_label)
        if statement.elseBranch != nil {
            this.lowerStatement(statement.elseBranch)
        }
        this.emitLabel(end_label)
    }

    lowerWhile(statement: WhileStmt) {
        var condition_label = this.newLabel("while_cond")
        var end_label = this.newLabel("while_end")
        this.emitLabel(condition_label)
        var condition = this.lowerExpression(statement.condition)
        var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
        branch.src1 = condition
        branch.target = end_label
        this.push(branch)
        this.loops.push(new MirLoopLabels(end_label, condition_label))
        this.lowerBlock(statement.body)
        this.loops.remove(this.loops.length - 1)
        var jump_back = MirInstr.make(MirOpcode.MoJump)
        jump_back.target = condition_label
        this.push(jump_back)
        this.emitLabel(end_label)
    }

    lowerFor(statement: ForStmt) {
        if statement.initializer != nil {
            this.lowerStatement(statement.initializer)
        }
        var condition_label = this.newLabel("for_cond")
        var continue_label = this.newLabel("for_continue")
        var end_label = this.newLabel("for_end")
        this.emitLabel(condition_label)
        if statement.condition != nil {
            var condition = this.lowerExpression(statement.condition)
            var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
            branch.src1 = condition
            branch.target = end_label
            this.push(branch)
        }
        this.loops.push(new MirLoopLabels(end_label, continue_label))
        this.lowerBlock(statement.body)
        this.loops.remove(this.loops.length - 1)
        this.emitLabel(continue_label)
        if statement.update != nil {
            this.lowerExpression(statement.update)
        }
        var jump_back = MirInstr.make(MirOpcode.MoJump)
        jump_back.target = condition_label
        this.push(jump_back)
        this.emitLabel(end_label)
    }

    /* for 值变量 in 容器：容器长度在对象头 +32，元素按下标取。
     * 目前覆盖 Vector<T>（含 Map.keys()/values() 返回的 Vector）与原生数组：
     * 两者的取元素都是 MoVectorGet（原生数组由后端按元素宽度换算）。 */
    /* for k, v in map：按槽位遍历（槽容量来自对象头 +40，空槽的键标签是 -1）。
     * element_from_key 为真时用于 Set：集合只有键，元素就是键槽里的值。 */
    lowerMapForeach(statement: ForeachStmt, element_from_key: bool) {
        var value_symbol = this.context.foreachValueSymbols[statement.nodeId]
        var key_symbol = this.context.foreachKeySymbols[statement.nodeId]
        var value_register = this.newRegister()
        if value_symbol != nil {
            value_symbol.mirRegister = value_register
        }
        var key_register = -1
        if key_symbol != nil && !element_from_key {
            key_register = this.newRegister()
            key_symbol.mirRegister = key_register
        }
        /* 浮点元素必须留在栈槽（SSE 按槽读） */
        if value_symbol != nil && value_symbol.type != nil && value_symbol.type.isFloat() {
            this.forcedSpills.push(value_register)
        }
        if key_register >= 0 && key_symbol != nil && key_symbol.type != nil &&
           key_symbol.type.isFloat() {
            this.forcedSpills.push(key_register)
        }
        var map_register = this.lowerExpression(statement.iterable)
        var index_register = this.newRegister()
        var start = MirInstr.make(MirOpcode.MoConstInt)
        start.dest = index_register
        start.intValue = 0
        this.push(start)
        var slot_arguments: Vector<int> = []
        slot_arguments.push(map_register)
        var slot_count = this.emitRuntimeHelper("rt_map_slot_count", slot_arguments)
        var condition_label = this.newLabel("mapeach_cond")
        var continue_label = this.newLabel("mapeach_continue")
        var end_label = this.newLabel("mapeach_end")
        this.emitLabel(condition_label)
        var condition = this.newRegister()
        var compare = MirInstr.make(MirOpcode.MoCompare)
        compare.dest = condition
        compare.src1 = index_register
        compare.src2 = slot_count
        compare.intValue = MirCompareOp.McLt
        this.push(compare)
        var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
        branch.src1 = condition
        branch.target = end_label
        this.push(branch)
        /* 空槽跳过 */
        var empty_arguments: Vector<int> = []
        empty_arguments.push(map_register)
        empty_arguments.push(index_register)
        var is_empty = this.emitRuntimeHelper("rt_map_slot_empty", empty_arguments)
        var skip = MirInstr.make(MirOpcode.MoJumpIfNotZero)
        skip.src1 = is_empty
        skip.target = continue_label
        this.push(skip)
        if key_register >= 0 {
            var key_arguments: Vector<int> = []
            key_arguments.push(map_register)
            key_arguments.push(index_register)
            var key_value = this.emitRuntimeHelper("rt_map_key_at", key_arguments)
            var move_key = MirInstr.make(MirOpcode.MoMove)
            move_key.dest = key_register
            move_key.src1 = key_value
            this.push(move_key)
        }
        if element_from_key {
            /* Set：元素就是键 */
            var element_arguments: Vector<int> = []
            element_arguments.push(map_register)
            element_arguments.push(index_register)
            var element_value = this.emitRuntimeHelper("rt_map_key_at", element_arguments)
            var move_element = MirInstr.make(MirOpcode.MoMove)
            move_element.dest = value_register
            move_element.src1 = element_value
            this.push(move_element)
            if value_symbol != nil && value_symbol.type != nil && value_symbol.type.isFloat() {
                this.forcedSpills.push(element_value)
            }
        } else {
            var value_arguments: Vector<int> = []
            value_arguments.push(map_register)
            value_arguments.push(index_register)
            var value_value = this.emitRuntimeHelper("rt_map_value_at", value_arguments)
            var move_value = MirInstr.make(MirOpcode.MoMove)
            move_value.dest = value_register
            move_value.src1 = value_value
            this.push(move_value)
            if value_symbol != nil && value_symbol.type != nil && value_symbol.type.isFloat() {
                this.forcedSpills.push(value_value)
            }
        }
        this.loops.push(new MirLoopLabels(end_label, continue_label))
        this.lowerBlock(statement.body)
        this.loops.remove(this.loops.length - 1)
        this.emitLabel(continue_label)
        var one = this.emitConstInt(1)
        var step = MirInstr.make(MirOpcode.MoAdd)
        step.dest = index_register
        step.src1 = index_register
        step.src2 = one
        this.push(step)
        var jump_back = MirInstr.make(MirOpcode.MoJump)
        jump_back.target = condition_label
        this.push(jump_back)
        this.emitLabel(end_label)
    }

    lowerForeach(statement: ForeachStmt) {
        /* for k, v in map：按哈希槽位遍历（跳过空槽），不能按 Vector 的下标走 */
        var iterable_type = this.context.nodeType(statement.iterable.nodeId)
        if this.isMapType(iterable_type) {
            this.lowerMapForeach(statement, false)
            return
        }
        /* for t in set：集合与 Map 同布局（值只存在键槽），按槽位遍历 */
        if this.isSetType(iterable_type) {
            this.lowerMapForeach(statement, true)
            return
        }
        var value_symbol = this.context.foreachValueSymbols[statement.nodeId]
        var key_symbol = this.context.foreachKeySymbols[statement.nodeId]
        var value_register = this.newRegister()
        if value_symbol != nil {
            value_symbol.mirRegister = value_register
        }
        var key_register = -1
        if key_symbol != nil {
            key_register = this.newRegister()
            key_symbol.mirRegister = key_register
        }
        /* 浮点元素必须留在栈槽（SSE 按槽读） */
        if value_symbol != nil && value_symbol.type != nil && value_symbol.type.isFloat() {
            this.forcedSpills.push(value_register)
        }
        var iterable = this.lowerExpression(statement.iterable)
        /* 下标 i = 0 */
        var index_register = this.newRegister()
        var start = MirInstr.make(MirOpcode.MoConstInt)
        start.dest = index_register
        start.intValue = 0
        this.push(start)
        /* 长度 = iterable.length（对象头 +32）；定长数组没有对象头，长度是类型常量 */
        var length_register = this.newRegister()
        if this.isInlineArrayType(iterable_type) {
            var length_constant = MirInstr.make(MirOpcode.MoConstInt)
            length_constant.dest = length_register
            length_constant.intValue = iterable_type.fixedLength
            this.push(length_constant)
        } else {
            var load_length = MirInstr.make(MirOpcode.MoLoadField)
            load_length.dest = length_register
            load_length.src1 = iterable
            load_length.intValue = 32
            this.push(load_length)
        }
        var condition_label = this.newLabel("each_cond")
        var continue_label = this.newLabel("each_continue")
        var end_label = this.newLabel("each_end")
        this.emitLabel(condition_label)
        var condition = this.newRegister()
        var compare = MirInstr.make(MirOpcode.MoCompare)
        compare.dest = condition
        compare.src1 = index_register
        compare.src2 = length_register
        compare.intValue = MirCompareOp.McLt
        this.push(compare)
        var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
        branch.src1 = condition
        branch.target = end_label
        this.push(branch)
        if key_register >= 0 {
            var move_key = MirInstr.make(MirOpcode.MoMove)
            move_key.dest = key_register
            move_key.src1 = index_register
            this.push(move_key)
        }
        /* 遍历取元素：原生数组按元素宽度直接读（窄元素不能走 8 字节的 rt_vec_get），
         * Vector 等容器走运行时（可能紧凑存放，esz 不一定 16） */
        var element_register = -1
        var foreach_collection_type = this.context.nodeType(statement.iterable.nodeId)
        if this.isInlineArrayType(foreach_collection_type) {
            element_register = this.newRegister()
            element_register = this.lowerPointerIndex(element_register, iterable, index_register,
                                                      foreach_collection_type.elementType,
                                                      false, -1)
        } else {
            var element_arguments: Vector<int> = []
            element_arguments.push(iterable)
            element_arguments.push(index_register)
            element_register = this.emitRuntimeHelper("rt_vec_get", element_arguments)
        }
        var move_element = MirInstr.make(MirOpcode.MoMove)
        move_element.dest = value_register
        move_element.src1 = element_register
        this.push(move_element)
        /* 浮点元素：临时量也要落栈槽（复制传播会把 value_register 的读数改到
         * element_register 上，那个寄存器同样必须留在栈里才读得到 SSE 值） */
        if value_symbol != nil && value_symbol.type != nil && value_symbol.type.isFloat() {
            this.forcedSpills.push(element_register)
        }
        this.loops.push(new MirLoopLabels(end_label, continue_label))
        this.lowerBlock(statement.body)
        this.loops.remove(this.loops.length - 1)
        this.emitLabel(continue_label)
        var one = this.emitConstInt(1)
        var step = MirInstr.make(MirOpcode.MoAdd)
        step.dest = index_register
        step.src1 = index_register
        step.src2 = one
        this.push(step)
        var jump_back = MirInstr.make(MirOpcode.MoJump)
        jump_back.target = condition_label
        this.push(jump_back)
        this.emitLabel(end_label)
    }

    /* switch：主体求值一次，逐个 case 值比较后跳转；命中后执行该 case 的
     * 语句组并跳到 end（不贯穿）。字符串主体走运行期字符串比较。 */
    lowerSwitch(statement: SwitchStmt) {
        var subject = this.lowerExpression(statement.subject)
        var subject_type = this.context.nodeType(statement.subject.nodeId)
        var subject_is_string = subject_type != nil && subject_type.isStringType()
        var end_label = this.newLabel("switch_end")
        var default_label = this.newLabel("switch_default")
        var case_labels: Vector<string> = []
        for case_node in statement.cases {
            case_labels.push(this.newLabel("switch_case"))
        }
        var case_index = 0
        for case_node in statement.cases {
            for case_value_expression in case_node.values {
                var case_value = this.lowerExpression(case_value_expression)
                var matched = this.newRegister()
                if subject_is_string {
                    var equals_instr = MirInstr.make(MirOpcode.MoStringEquals)
                    equals_instr.dest = matched
                    equals_instr.src1 = subject
                    equals_instr.src2 = case_value
                    this.push(equals_instr)
                } else {
                    var compare = MirInstr.make(MirOpcode.MoCompare)
                    compare.dest = matched
                    compare.src1 = subject
                    compare.src2 = case_value
                    compare.intValue = MirCompareOp.McEq
                    this.push(compare)
                }
                var branch = MirInstr.make(MirOpcode.MoJumpIfNotZero)
                branch.src1 = matched
                branch.target = case_labels[case_index]
                this.push(branch)
            }
            case_index += 1
        }
        var jump_default = MirInstr.make(MirOpcode.MoJump)
        jump_default.target = default_label
        this.push(jump_default)
        case_index = 0
        for case_node in statement.cases {
            this.emitLabel(case_labels[case_index])
            this.lowerBlock(case_node.body)
            var jump_end = MirInstr.make(MirOpcode.MoJump)
            jump_end.target = end_label
            this.push(jump_end)
            case_index += 1
        }
        this.emitLabel(default_label)
        if statement.defaultBody != nil {
            this.lowerBlock(statement.defaultBody)
        }
        this.emitLabel(end_label)
    }

    /* 多变量绑定 / 容器解构：
     *   * 右值是多返回值调用 → 从隐藏返回缓冲里逐槽取出（每槽 8 字节）；
     *   * 其它情况按旧规则把右值当容器，按下标逐个取出。 */
    lowerTupleDeclaration(statement: TupleVarDeclStmt) {
        if !this.context.tupleSymbols.has(statement.nodeId) {
            return
        }
        var symbols = this.context.tupleSymbols[statement.nodeId]
        if this.multiReturnCallee(statement.initializer) != nil {
            this.multiReturnWanted = true
            var buffer = this.lowerExpression(statement.initializer)
            this.multiReturnWanted = false
            var slot_index = 0
            while slot_index < symbols.length {
                var slot_symbol = symbols[slot_index]
                var slot_value = this.newRegister()
                var slot_load = MirInstr.make(MirOpcode.MoLoadField)
                slot_load.dest = slot_value
                slot_load.src1 = buffer
                slot_load.intValue = slot_index * 8
                slot_load.elementWidth = 8
                slot_load.isFloatField = slot_symbol.type != nil && slot_symbol.type.isFloat()
                this.push(slot_load)
                slot_symbol.mirRegister = slot_value
                /* 计数由被调方在 return 时转移过来，这里只登记释放责任 */
                if this.isArcType(slot_symbol.type) {
                    this.recordArc(slot_value)
                }
                slot_index += 1
            }
            return
        }
        var container = this.lowerExpression(statement.initializer)
        var index = 0
        while index < symbols.length {
            var index_register = this.emitConstInt(index)
            var get_arguments: Vector<int> = []
            get_arguments.push(container)
            get_arguments.push(index_register)
            var loaded = this.emitRuntimeHelper("rt_vec_get", get_arguments)
            var element = this.newRegister()
            var move = MirInstr.make(MirOpcode.MoMove)
            move.dest = element
            move.src1 = loaded
            this.push(move)
            var symbol = symbols[index]
            symbol.mirRegister = element
            if this.isArcType(symbol.type) {
                this.emitRetainRegister(element)
                this.recordArc(element)
            }
            index += 1
        }
    }

    lowerReturn(statement: ReturnStmt) {
        /* 多返回值：逐值写进调用方给的隐藏返回缓冲（每槽 8 字节）。
         * 引用值按"所有权转移"处理：借用的补一次 retain 交给调用方，
         * 随后统一释放本层的局部。 */
        if statement.values.length > 0 && this.multiReturnBufferRegister >= 0 {
            var slot_index = 0
            for value_expression in statement.values {
                var slot_value = this.lowerExpression(value_expression)
                var slot_type = this.context.nodeType(value_expression.nodeId)
                if this.isArcType(slot_type) && !this.ownsResult(value_expression) {
                    this.emitRetainRegister(slot_value)
                }
                var slot_store = MirInstr.make(MirOpcode.MoStoreField)
                slot_store.src1 = this.multiReturnBufferRegister
                slot_store.src2 = slot_value
                slot_store.intValue = slot_index * 8
                slot_store.elementWidth = 8
                slot_store.isFloatField = slot_type != nil && slot_type.isFloat()
                this.push(slot_store)
                slot_index += 1
            }
            var multi_return = MirInstr.make(MirOpcode.MoReturn)
            multi_return.src1 = this.multiReturnBufferRegister
            this.releaseArcRange(0, this.arcCount, -1)
            this.push(multi_return)
            return
        }
        var ret = MirInstr.make(MirOpcode.MoReturn)
        if statement.value != nil {
            var returned = this.lowerExpression(statement.value)
            var value_type = this.context.nodeType(statement.value.nodeId)
            /* 按值返回内联值：整块拷进调用方给的缓冲，返回值就是这块缓冲的地址 */
            if this.returnBufferRegister >= 0 && this.isInlineValueType(value_type) {
                var copy_bytes = this.inlineValueBytes(value_type)
                var copy_out = MirInstr.make(MirOpcode.MoCopyBytes)
                copy_out.src1 = this.returnBufferRegister
                copy_out.src2 = returned
                copy_out.intValue = copy_bytes
                this.push(copy_out)
                ret.src1 = this.returnBufferRegister
                this.releaseArcRange(0, this.arcCount, -1)
                this.push(ret)
                return
            }
            ret.src1 = returned
            var return_type = this.declaredReturnType
            if return_type == nil {
                return_type = this.context.nodeType(statement.value.nodeId)
            }
            /* 泛型函数的声明返回类型会被擦成 any（Vector<U> 之类），此时按
             * 被返回值自身的静态类型判断要不要转移计数，否则局部对象会在
             * return 前被 release 掉，调用方拿到悬垂指针。 */
            if !this.isArcType(return_type) {
                var value_static_type = this.context.nodeType(statement.value.nodeId)
                if this.isArcType(value_static_type) {
                    return_type = value_static_type
                }
            }
            /* 返回值要交给调用方一个计数：新建值本身已带一份；借用值要补 retain。
             * 例外：借用的值正好是本作用域登记的局部变量 —— 把它自己那份计数
             * 直接"移"给调用方（不 retain、也不在下面 release），两边都不漏。 */
            var move_register = -1
            if this.isArcType(return_type) && !this.ownsResult(statement.value) {
                if statement.value is IdentifierExpr {
                    var move_symbol = this.context.nodeSymbol(statement.value.nodeId)
                    if move_symbol != nil && move_symbol.mirRegister >= 0 &&
                       this.isArcTracked(move_symbol.mirRegister) {
                        move_register = move_symbol.mirRegister
                    }
                }
                if move_register < 0 {
                    this.emitRetainRegister(returned)
                }
            }
            this.releaseArcRange(0, this.arcCount, move_register)
            this.push(ret)
            return
        }
        this.releaseArcRange(0, this.arcCount, -1)
        this.push(ret)
    }

    emitLabel(name: string) {
        var label = MirInstr.make(MirOpcode.MoLabel)
        label.target = name
        this.push(label)
    }

    /* ---------------------------------------------------------------- 表达式 */

    lowerExpression(expression: ExprNode): int {
        if expression == nil {
            return this.emitConstInt(0)
        }
        if expression is IntLiteralExpr {
            return this.emitConstInt((expression as IntLiteralExpr).value)
        }
        if expression is CharacterLiteralExpr {
            return this.emitConstInt((expression as CharacterLiteralExpr).value)
        }
        if expression is BoolLiteralExpr {
            var bool_literal = expression as BoolLiteralExpr
            if bool_literal.value {
                return this.emitConstInt(1)
            }
            return this.emitConstInt(0)
        }
        if expression is FloatLiteralExpr {
            return this.emitConstFloat((expression as FloatLiteralExpr).value)
        }
        if expression is StringLiteralExpr {
            return this.emitConstString((expression as StringLiteralExpr).value)
        }
        if expression is NilLiteralExpr {
            return this.emitConstInt(0)
        }
        if expression is ThisExpr {
            if this.thisRegister < 0 {
                this.backendError(expression, "this 只能出现在实例方法中")
                return this.emitConstInt(0)
            }
            return this.thisRegister
        }
        if expression is SuperExpr {
            /* 单独出现的 super 就是 this（父类方法调用走 lowerSuperMethodCall） */
            if this.thisRegister < 0 {
                this.backendError(expression, "super 只能出现在实例方法中")
                return this.emitConstInt(0)
            }
            return this.thisRegister
        }
        if expression is ArrayLiteralExpr {
            /* 期望类型是定长数组 T[N]：按内联缓冲构造（不能当 Vector 对象用） */
            var literal_type = this.context.nodeType(expression.nodeId)
            if this.isInlineArrayType(literal_type) {
                return this.lowerInlineArrayLiteral(expression as ArrayLiteralExpr, literal_type)
            }
            return this.lowerArrayLiteral(expression as ArrayLiteralExpr)
        }
        if expression is MapLiteralExpr {
            return this.lowerMapLiteral(expression as MapLiteralExpr)
        }
        if expression is IndexExpr {
            var index_value_result = this.lowerIndexRead(expression as IndexExpr)
            /* 浮点下标读（Vector<float64> 之类）的结果必须留在栈槽：SSE 按槽读操作数 */
            var index_result_type = this.context.nodeType(expression.nodeId)
            if index_result_type != nil && index_result_type.isFloat() {
                this.forcedSpills.push(index_value_result)
            }
            return index_value_result
        }
        if expression is SizeofExpr {
            /* sizeof 在语义阶段已折叠成编译期常量（类型宽度 / 类布局大小） */
            return this.emitConstInt(this.context.nodeConstant(expression.nodeId))
        }
        if expression is AddressOfExpr {
            return this.lowerAddressOf(expression as AddressOfExpr)
        }
        if expression is CastExpr {
            return this.lowerCast(expression as CastExpr)
        }
        if expression is DereferenceExpr {
            return this.lowerDereference(expression as DereferenceExpr)
        }
        if expression is NewExpr {
            return this.lowerNew(expression as NewExpr)
        }
        if expression is StructLiteralExpr {
            return this.lowerStructLiteral(expression as StructLiteralExpr)
        }
        if expression is IsExpr {
            return this.lowerIsInstance(expression as IsExpr)
        }
        if expression is LambdaExpr {
            return this.lowerLambda(expression as LambdaExpr)
        }
        if expression is AsExpr {
            /* as：不做运行期检查的窄化转换，直接沿用操作数的指针 */
            return this.lowerExpression((expression as AsExpr).operand)
        }
        if expression is MemberExpr {
            return this.lowerMemberRead(expression as MemberExpr)
        }
        if expression is IdentifierExpr {
            return this.lowerIdentifier(expression as IdentifierExpr)
        }
        if expression is BinaryExpr {
            return this.lowerBinary(expression as BinaryExpr)
        }
        if expression is UnaryExpr {
            return this.lowerUnary(expression as UnaryExpr)
        }
        if expression is AssignExpr {
            return this.lowerAssign(expression as AssignExpr)
        }
        if expression is CallExpr {
            var call_result = this.lowerCall(expression as CallExpr)
            /* 返回浮点的调用结果同样必须留在栈槽（SSE 读写的是槽） */
            var call_result_type = this.context.nodeType(expression.nodeId)
            if call_result_type != nil && call_result_type.isFloat() {
                this.forcedSpills.push(call_result)
            }
            return call_result
        }
        if expression is TernaryExpr {
            return this.lowerTernary(expression as TernaryExpr)
        }
        if expression is PrefixIncDecExpr {
            return this.lowerIncDec(expression as ExprNode,
                                    (expression as PrefixIncDecExpr).operand,
                                    (expression as PrefixIncDecExpr).operatorText, false)
        }
        if expression is PostfixIncDecExpr {
            return this.lowerIncDec(expression as ExprNode,
                                    (expression as PostfixIncDecExpr).operand,
                                    (expression as PostfixIncDecExpr).operatorText, true)
        }
        this.backendError(expression, "MIR 暂不支持该表达式：" + expression.describe())
        return this.emitConstInt(0)
    }

    lowerIdentifier(expression: IdentifierExpr): int {
        var symbol = this.context.nodeSymbol(expression.nodeId)
        if symbol == nil {
            this.backendError(expression, "未解析的标识符 '" + expression.name + "'")
            return this.emitConstInt(0)
        }
        if symbol.mirRegister >= 0 {
            var frame = this.currentLambdaFrame()
            if frame != nil && symbol.mirRegister < frame.baseRegister {
                /* 闭包捕获的外层局部变量 */
                return this.lowerCapturedRead(symbol.mirRegister)
            }
            return symbol.mirRegister
        }
        if symbol.kind == SymbolKind.SkGlobal {
            /* const 全局量按编译期常量内联：字符串常量没有静态初始化数据，
             * 建对象只能在运行期做，直接内联最稳。 */
            var const_value = this.globalConstant(symbol)
            if const_value >= 0 {
                return const_value
            }
            var global_dest = this.newRegister()
            var load_global = MirInstr.make(MirOpcode.MoLoadGlobal)
            load_global.dest = global_dest
            load_global.symbol = symbol.qualifiedName
            this.push(load_global)
            return global_dest
        }
        this.backendError(expression, "MIR 暂不支持读取 '" + expression.name + "'")
        return this.emitConstInt(0)
    }

    /* const 全局量（字面量初值）→ 编译期常量；不是常量返回 -1。 */
    globalConstant(symbol: Symbol): int {
        var declaration = symbol.declaration
        if declaration == nil || !(declaration is GlobalVarDeclNode) {
            return -1
        }
        var typed_global = declaration as GlobalVarDeclNode
        if typed_global.isMutable || typed_global.initializer == nil {
            return -1
        }
        if typed_global.initializer is StringLiteralExpr {
            return this.emitConstString((typed_global.initializer as StringLiteralExpr).value)
        }
        if typed_global.initializer is IntLiteralExpr {
            return this.emitConstInt((typed_global.initializer as IntLiteralExpr).value)
        }
        return -1
    }

    lowerBinary(expression: BinaryExpr): int {        var operator_text = expression.operatorText
        /* && / || 需要短路求值，用分支表达 */
        if operator_text == "&&" || operator_text == "||" {
            return this.lowerLogical(expression)
        }
        var left = this.lowerExpression(expression.left)
        var right = this.lowerExpression(expression.right)
        /* 字符串拼接：任一侧是 string（另一侧需已是 string，显式转换） */
        if operator_text == "+" {
            var left_kind = this.context.nodeType(expression.left.nodeId)
            var right_kind = this.context.nodeType(expression.right.nodeId)
            var string_operand = (left_kind != nil && left_kind.isStringType()) ||
                                 (right_kind != nil && right_kind.isStringType())
            if string_operand {
                /* 非字符串一侧按 toString 转换（数值/布尔/对象/泛型值都要转） */
                var concat_left = left
                var concat_right = right
                var left_converted = false
                var right_converted = false
                if left_kind == nil || !left_kind.isStringType() {
                    concat_left = this.emitTextValueFrom(left, left_kind)
                    left_converted = true
                }
                if right_kind == nil || !right_kind.isStringType() {
                    concat_right = this.emitTextValueFrom(right, right_kind)
                    right_converted = true
                }
                var concat_dest = this.newRegister()
                var concat = MirInstr.make(MirOpcode.MoStringConcat)
                concat.dest = concat_dest
                concat.src1 = concat_left
                concat.src2 = concat_right
                this.push(concat)
                /* 拼接结果拷走内容后，两个操作数如果是新建值，临时计数要归还
                 * （否则每个字面量参与一次拼接就漏一个对象）。 */
                if left_converted || this.ownsResult(expression.left) {
                    this.emitReleaseRegister(concat_left)
                }
                if right_converted || this.ownsResult(expression.right) {
                    this.emitReleaseRegister(concat_right)
                }
                return concat_dest
            }
            /* 原生数组 a + b：走 Array.concat（对象头 + 紧凑数据），不能按指针相加 */
            if left_kind != nil && left_kind.isNativeArray() &&
               right_kind != nil && right_kind.isNativeArray() &&
               !this.isInlineArrayType(left_kind) && !this.isInlineArrayType(right_kind) {
                var array_class = this.context.findClassInPackage("Array", "runtime")
                if array_class != nil {
                    var concat_methods = array_class.findMethods("concat")
                    if concat_methods.length > 0 {
                        var array_arguments: Vector<int> = []
                        array_arguments.push(left)
                        array_arguments.push(right)
                        var concat_call = MirInstr.make(MirOpcode.MoCallMethod)
                        concat_call.dest = this.newRegister()
                        concat_call.arguments = array_arguments
                        concat_call.symbol = mir_method_symbol("runtime", "Array", "concat")
                        this.push(concat_call)
                        this.requestedSymbols.push(concat_methods[0].symbol)
                        return concat_call.dest
                    }
                }
            }
        }
        var opcode = mir_binary_opcode(operator_text)
        if opcode == 0 {
            this.backendError(expression, "MIR 暂不支持运算符 '" + operator_text + "'")
            return this.emitConstInt(0)
        }
        if opcode == MirOpcode.MoCompare {
            var dest = this.newRegister()
            var compare = MirInstr.make(MirOpcode.MoCompare)
            compare.dest = dest
            compare.src1 = left
            compare.src2 = right
            compare.intValue = mir_compare_code(operator_text)
            var compare_left_type = this.context.nodeType(expression.left.nodeId)
            var compare_right_type = this.context.nodeType(expression.right.nodeId)
            var right_is_string = compare_right_type != nil && compare_right_type.isStringType()
            var right_is_nil = compare_right_type != nil && compare_right_type.isNil()
            var left_is_nil = compare_left_type != nil && compare_left_type.isNil()
            /* 泛型参数（T）的比较：y2 的实参按原值传递（不装箱），这里直接按
             * 64 位有符号整数比较；数值实例化（maxOf(3, 9)）语义正确。 */
            if compare_left_type != nil && compare_left_type.isFloat() {
                compare.typeName = "float64"
            } else if compare_left_type != nil && compare_left_type.isStringType() &&
                      right_is_string {
                /* 只有两侧都是字符串才按内容比较（strcmp）。
                 * `s == nil` 必须按指针比较，否则会去读 nil 的 data 字段。 */
                compare.typeName = "string"
            } else if right_is_nil || left_is_nil {
                compare.typeName = "pointer"
            }
            this.push(compare)
            /* 比较用的临时量（字面量 / 拼接结果）用完即还：比较本身不持有引用。
             * 词法/语法阶段每比较一次标识符就会造一个字符串对象，不还就是硬泄漏。 */
            if this.ownsResult(expression.left) {
                this.emitReleaseRegister(left)
            }
            if this.ownsResult(expression.right) {
                this.emitReleaseRegister(right)
            }
            return dest
        }
        var result_register = this.emitBinary(opcode, left, right)
        /* 运算结果是新建的，但两个操作数若是临时量也要归还 */
        if this.ownsResult(expression.left) {
            this.emitReleaseRegister(left)
        }
        if this.ownsResult(expression.right) {
            this.emitReleaseRegister(right)
        }
        /* 浮点算术：标记结果类型，后端据此走 SSE */
        var left_type = this.context.nodeType(expression.left.nodeId)
        var right_type = this.context.nodeType(expression.right.nodeId)
        var result_is_float = (left_type != nil && left_type.isFloat()) ||
                              (right_type != nil && right_type.isFloat())
        if result_is_float {
            var last_index = this.currentFunction.instructions.length - 1
            var last_instr = this.currentFunction.instructions[last_index]
            last_instr.typeName = "float64"
            this.forcedSpills.push(result_register)
        }
        return result_register
    }

    /* && / ||：短路求值并归一化成 0/1。
     *   &&: dest=0; if !left goto end; if !right goto end; dest=1
     *   ||: dest=1; if left  goto end; if right  goto end; dest=0 */
    lowerLogical(expression: BinaryExpr): int {
        var dest = this.newRegister()
        var end_label = this.newLabel("logic_end")
        var is_and = expression.operatorText == "&&"
        var initial = 1
        if is_and {
            initial = 0
        }
        var init_instr = MirInstr.make(MirOpcode.MoConstInt)
        init_instr.dest = dest
        init_instr.intValue = initial
        this.push(init_instr)
        var left = this.lowerExpression(expression.left)
        var check_left = MirInstr.make(MirOpcode.MoJumpIfZero)
        if !is_and {
            check_left.opcode = MirOpcode.MoJumpIfNotZero
        }
        check_left.src1 = left
        check_left.target = end_label
        this.push(check_left)
        var right = this.lowerExpression(expression.right)
        var check_right = MirInstr.make(MirOpcode.MoJumpIfZero)
        if !is_and {
            check_right.opcode = MirOpcode.MoJumpIfNotZero
        }
        check_right.src1 = right
        check_right.target = end_label
        this.push(check_right)
        var set_result = MirInstr.make(MirOpcode.MoConstInt)
        set_result.dest = dest
        if is_and {
            set_result.intValue = 1
        } else {
            set_result.intValue = 0
        }
        this.push(set_result)
        this.emitLabel(end_label)
        return dest
    }

    lowerUnary(expression: UnaryExpr): int {
        var operand = this.lowerExpression(expression.operand)
        if expression.operatorText == "-" {
            var negated = this.emitUnary(MirOpcode.MoNeg, operand)
            /* 浮点取负：翻转符号位，不能按整数求补 */
            var operand_type = this.context.nodeType(expression.operand.nodeId)
            if operand_type != nil && operand_type.isFloat() {
                var neg_index = this.currentFunction.instructions.length - 1
                var neg_instr = this.currentFunction.instructions[neg_index]
                neg_instr.typeName = "float64"
                this.forcedSpills.push(negated)
            }
            return negated
        }
        if expression.operatorText == "!" {
            return this.emitUnary(MirOpcode.MoLogicalNot, operand)
        }
        if expression.operatorText == "~" {
            return this.emitUnary(MirOpcode.MoBitNot, operand)
        }
        return operand
    }

    lowerAssign(expression: AssignExpr): int {
        var value = this.lowerExpression(expression.value)
        if expression.operatorText != "=" {
            var current = this.lowerExpression(expression.target)
            var base_operator = compound_base_operator(expression.operatorText)
            var target_type = this.context.nodeType(expression.target.nodeId)
            /* 字符串的 `s += x` 是拼接，不能按整数加法发射（否则拼的是指针） */
            if base_operator == "+" && target_type != nil && target_type.isStringType() {
                /* 右值不是字符串时先转文本（s += 5 / s += 对象） */
                var value_kind = this.context.nodeType(expression.value.nodeId)
                var concat_value = value
                var value_converted = false
                if value_kind == nil || !value_kind.isStringType() {
                    concat_value = this.emitTextValueFrom(value, value_kind)
                    value_converted = true
                }
                var concat_dest = this.newRegister()
                var concat = MirInstr.make(MirOpcode.MoStringConcat)
                concat.dest = concat_dest
                concat.src1 = current
                concat.src2 = concat_value
                this.push(concat)
                if value_converted || this.ownsResult(expression.value) {
                    this.emitReleaseRegister(concat_value)
                }
                value = concat_dest
            } else {
                var opcode = mir_binary_opcode(base_operator)
                if opcode == 0 {
                    this.backendError(expression, "MIR 暂不支持复合赋值 '" + expression.operatorText + "'")
                    return value
                }
                value = this.emitBinary(opcode, current, value)
                /* 浮点复合赋值（总 += x）：必须标记成浮点，否则后端按整数做位加法 */
                if target_type != nil && target_type.isFloat() {
                    var compound_index = this.currentFunction.instructions.length - 1
                    var compound_instr = this.currentFunction.instructions[compound_index]
                    compound_instr.typeName = "float64"
                    this.forcedSpills.push(value)
                }
            }
        }
        if expression.target is IndexExpr {
            var index_target = expression.target as IndexExpr
            var vector_value = this.lowerExpression(index_target.receiver)
            var index_value = this.lowerExpression(index_target.index)
            /* 原生数组：紧凑按元素宽度写入（byte[] 就是 1 字节，不能装箱） */
            var collection_type = this.context.nodeType(index_target.receiver.nodeId)
            /* 定长数组 T[N] 的下标写：base 是首元素地址，按元素宽度写 */
            if this.isInlineArrayType(collection_type) {
                return this.lowerPointerIndex(value, vector_value, index_value,
                                              collection_type.elementType, true, value)
            }
            if collection_type != nil && collection_type.isNativeArray() {
                var store_native = MirInstr.make(MirOpcode.MoArrayStore)
                store_native.src1 = vector_value
                store_native.src2 = index_value
                store_native.intValue = native_element_size(collection_type.elementType)
                var native_arguments: Vector<int> = []
                native_arguments.push(value)
                store_native.arguments = native_arguments
                this.push(store_native)
                return value
            }
            /* p[i] = v（Ptr<T>）：按元素宽度写到 base + i*sizeof(T) */
            if collection_type != nil && collection_type.isPointer() &&
               collection_type.elementType != nil {
                return this.lowerPointerIndex(value, vector_value, index_value,
                                              collection_type.elementType, true, value)
            }
            /* Vector / Map 的下标写：交给运行时（esz 换算 / 哈希探测只有一份实现） */
            if this.isMapType(collection_type) {
                var map_arguments: Vector<int> = []
                map_arguments.push(vector_value)
                map_arguments.push(index_value)
                map_arguments.push(value)
                this.appendTagArgument(map_arguments,
                    this.element_tag(this.context.nodeType(index_target.index.nodeId)))
                this.appendTagArgument(map_arguments,
                    this.element_tag(this.context.nodeType(expression.value.nodeId)))
                this.emitRuntimeHelper("rt_map_set", map_arguments)
                /* 运行时已把元素 retain 进表：新建右值的临时计数归还 */
                if this.ownsResult(expression.value) {
                    this.emitReleaseRegister(value)
                }
                return value
            }
            var store_arguments: Vector<int> = []
            store_arguments.push(vector_value)
            store_arguments.push(index_value)
            store_arguments.push(value)
            this.appendTagArgument(store_arguments,
                this.element_tag(this.context.nodeType(expression.value.nodeId)))
            this.emitRuntimeHelper("rt_vec_set", store_arguments)
            if this.ownsResult(expression.value) {
                this.emitReleaseRegister(value)
            }
            return value
        }
        if expression.target is MemberExpr {
            return this.lowerFieldWrite(expression.target as MemberExpr, value,
                                        expression.value)
        }
        if expression.target is DereferenceExpr {
            var dereference_target = expression.target as DereferenceExpr
            var pointer = this.lowerExpression(dereference_target.operand)
            var store_indirect = MirInstr.make(MirOpcode.MoStoreIndirect)
            /* 指向字节的指针只写 1 字节，否则会把后面 7 个字节一起清零 */
            if this.pointsToByte(this.context.nodeType(dereference_target.operand.nodeId)) {
                store_indirect = MirInstr.make(MirOpcode.MoStoreIndirectByte)
            }
            store_indirect.src1 = pointer
            store_indirect.src2 = value
            this.push(store_indirect)
            return value
        }
        if expression.target is IdentifierExpr {
            var target_symbol = this.context.nodeSymbol(expression.target.nodeId)
            if target_symbol != nil && target_symbol.kind == SymbolKind.SkGlobal {
                var target_type = this.context.nodeType(expression.target.nodeId)
                if this.isArcType(target_type) {
                    /* 全局是持有者：先取旧值，再 retain 新值，写入后放掉旧值。
                     * 先 retain 再 release 保证自赋值（g = g）不会提前释放。 */
                    var old_global = this.newRegister()
                    var load_old = MirInstr.make(MirOpcode.MoLoadGlobal)
                    load_old.dest = old_global
                    load_old.symbol = target_symbol.qualifiedName
                    this.push(load_old)
                    this.emitRetainRegister(value)
                    var global_store = MirInstr.make(MirOpcode.MoStoreGlobal)
                    global_store.src1 = value
                    global_store.symbol = target_symbol.qualifiedName
                    this.push(global_store)
                    this.emitReleaseRegister(old_global)
                    if this.ownsResult(expression.value) {
                        this.emitReleaseRegister(value)
                    }
                    return value
                }
                var plain_global_store = MirInstr.make(MirOpcode.MoStoreGlobal)
                plain_global_store.src1 = value
                plain_global_store.symbol = target_symbol.qualifiedName
                this.push(plain_global_store)
                return value
            }
            if target_symbol != nil && target_symbol.mirRegister >= 0 {
                var target_register = target_symbol.mirRegister
                var local_type = this.context.nodeType(expression.target.nodeId)
                /* 定长数组 / POD 结构体是值类型：赋值按字节整体拷贝（副本互不影响） */
                if this.isInlineValueType(local_type) {
                    var value_bytes = this.inlineValueBytes(local_type)
                    var copy_value = MirInstr.make(MirOpcode.MoCopyBytes)
                    copy_value.src1 = target_register
                    copy_value.src2 = value
                    copy_value.intValue = value_bytes
                    this.push(copy_value)
                    return value
                }
                if this.isArcType(local_type) {
                    /* 局部是持有者：借用的右值补计数；随后放掉旧值再写入。
                     * 右值是新建值时直接接管它的那份计数，不能再 release。 */
                    if !this.ownsResult(expression.value) {
                        this.emitRetainRegister(value)
                    }
                    if this.isArcTracked(target_register) {
                        this.emitReleaseRegister(target_register)
                    }
                    var arc_move = MirInstr.make(MirOpcode.MoMove)
                    arc_move.dest = target_register
                    arc_move.src1 = value
                    this.push(arc_move)
                    /* 首次给这个槽赋值（形参 / 之前不是持有者）：登记为持有 */
                    this.recordArc(target_register)
                    return value
                }
                var move = MirInstr.make(MirOpcode.MoMove)
                move.dest = target_register
                move.src1 = value
                this.push(move)
                return value
            }
        }
        this.backendError(expression, "MIR 暂不支持该赋值目标")
        return value
    }

    /* ---------------------------------------------------------------- 对象 */

    /* new T(...)：分配对象块、写字段默认值、调用构造函数。 */
    lowerNew(expression: NewExpr): int {
        /* new String()：字符串对象（数据内联在 +56，长度 0），与字面量的对象布局一致 */
        var new_type = this.context.nodeType(expression.nodeId)
        if new_type != nil && new_type.isStringType() {
            return this.emitConstString("")
        }
        /* 原生数组：new byte[](n) → Array 对象 + 紧凑数据缓冲 */
        var probe_type = this.context.nodeType(expression.nodeId)
        if probe_type != nil && probe_type.isNativeArray() {
            return this.lowerNewArray(expression, probe_type)
        }
        /* Map 容器：生成内联哈希表对象（字段布局与 runtime.Map 一致，
         * 因此 .length 等成员读仍然正确），不走普通对象分配。 */
        if this.isMapType(this.context.nodeType(expression.nodeId)) {
            return this.lowerNewMap(expression)
        }
        var class_info = this.context.nodeClass(expression.nodeId)
        if class_info == nil {
            this.backendError(expression, "MIR 无法解析 new 的类型")
            return this.emitConstInt(0)
        }
        /* POD 结构体：堆上分配裸内存（无对象头、calloc 清零），返回 Ptr<Struct> */
        if class_info.isPodStruct() {
            var raw_bytes = class_info.objectSize
            if raw_bytes < 1 {
                raw_bytes = 1
            }
            var raw_instruction = MirInstr.make(MirOpcode.MoNewBytes)
            raw_instruction.dest = this.newRegister()
            raw_instruction.intValue = raw_bytes
            this.push(raw_instruction)
            return raw_instruction.dest
        }
        var object_register = this.newRegister()
        var new_instr = MirInstr.make(MirOpcode.MoNewObject)
        new_instr.dest = object_register
        new_instr.className = class_info.qualifiedName
        new_instr.intValue = class_info.objectSize
        this.push(new_instr)
        this.emitFieldDefaults(class_info, object_register)
        var constructor = class_info.findConstructor()
        if constructor != nil {
            var arguments: Vector<int> = []
            var fresh_arguments: Vector<int> = []
            arguments.push(object_register)
            var constructor_arguments: Vector<int> = this.lowerCallArguments(expression.arguments,
                                                                              constructor.symbol,
                                                                              false,
                                                                              fresh_arguments)
            for constructor_argument in constructor_arguments {
                arguments.push(constructor_argument)
            }
            var call = MirInstr.make(MirOpcode.MoCallMethod)
            call.dest = this.newRegister()
            call.arguments = arguments
            /* 构造可能继承自父类（class MyError extends Error {} 没有自己的 init），
             * 符号必须按**声明该 init 的类**生成，否则链接时找不到 _YI_M_子类_init。 */
            var constructor_owner = class_info
            if constructor.symbol != nil && constructor.symbol.ownerClass != nil {
                constructor_owner = constructor.symbol.ownerClass
            }
            call.symbol = mir_method_symbol(constructor_owner.packageName,
                                            constructor_owner.name, "init")
            this.push(call)
            this.releaseFreshRegisters(fresh_arguments)
            this.emitExceptionCheck()
            this.requestedSymbols.push(constructor.symbol)
        }
        return object_register
    }

    /* 结构体字面量：在栈上开一块临时内联缓冲，清零后按字段名写入。
     * 值的语义是"这块缓冲的首地址"，与 POD 结构体变量的表示一致。 */
    lowerStructLiteral(expression: StructLiteralExpr): int {
        var class_info = this.context.nodeClass(expression.nodeId)
        if class_info == nil {
            this.backendError(expression, "MIR 无法解析结构体字面量的类型")
            return this.emitConstInt(0)
        }
        var bytes = class_info.objectSize
        if bytes < 1 {
            bytes = 1
        }
        var buffer = this.newRegister()
        this.markWide(buffer, bytes)
        var clear = MirInstr.make(MirOpcode.MoZeroBytes)
        clear.src1 = buffer
        clear.intValue = bytes
        this.push(clear)
        for entry in expression.fields {
            var field = class_info.findField(entry.name)
            if field == nil || field.offset < 0 {
                continue
            }
            if this.isInlineArrayType(field.type) {
                this.emitPodArrayFieldStore(buffer, field, -1, entry.value)
                continue
            }
            var value = this.lowerExpression(entry.value)
            this.emitPodFieldStore(buffer, field, value)
        }
        return buffer
    }

    /* ---------------------------------------------------------------- 原生数组 */

    /* new T[](n)：长度与容量都等于 n，元素按元素宽度紧凑存放。
     * new T[N]（定长写法）没有实参，长度直接取类型里的固定长度。 */
    lowerNewArray(expression: NewExpr, array_type: TypeInfo): int {
        var count_register = -1
        if expression.arguments.length > 0 {
            count_register = this.lowerExpression(expression.arguments[0].value)
        } else if array_type.fixedLength >= 0 {
            count_register = this.emitConstInt(array_type.fixedLength)
        } else {
            count_register = this.emitConstInt(0)
        }
        var element_type = array_type.elementType
        var instruction = MirInstr.make(MirOpcode.MoNewArray)
        instruction.dest = this.newRegister()
        instruction.src1 = count_register
        instruction.intValue = native_element_size(element_type)
        instruction.src2 = this.emitConstInt(this.element_tag(element_type))
        this.push(instruction)
        return instruction.dest
    }

    /* ---------------------------------------------------------------- 闭包 */

    /* 匿名函数 → 闭包对象。闭包体编译成一个独立的 MIR 函数，隐含第 0 个
     * 形参是 env（闭包对象）；体里引用到的外层变量按"外层栈帧 + 槽偏移"
     * 读取（env[8] 保存的是外层函数生成闭包时的 rbp）。 */
    lowerLambda(expression: LambdaExpr): int {
        var outer_function = this.currentFunction
        var outer_next_register = this.nextRegister
        var outer_next_label = this.nextLabel
        var outer_loops = this.loops
        var outer_forced = this.forcedSpills
        var outer_this = this.thisRegister
        var outer_unwind = this.unwindLabel
        var outer_try_labels = this.tryCatchLabels
        var outer_return_buffer = this.returnBufferRegister
        var outer_multi_return_buffer = this.multiReturnBufferRegister
        /* ARC 登记表也要按函数隔离：闭包体自己的局部要自己释放，
         * 绝不能继承外层的 arcOwned（否则 return 时会把外层寄存器当本层
         * 局部去 release，把外层还活着的对象计数减掉）。 */
        var outer_arc_owned = this.arcOwned
        var outer_arc_count = this.arcCount
        var outer_arc_marks = this.arcMarks
        var outer_arc_mark_count = this.arcMarkCount
        var outer_deinit_symbols = this.deinitSymbols
        this.lambdaFunctions.push(this.buildLambdaFunction(expression, outer_function))
        this.currentFunction = outer_function
        this.nextRegister = outer_next_register
        this.nextLabel = outer_next_label
        this.loops = outer_loops
        this.forcedSpills = outer_forced
        this.thisRegister = outer_this
        this.unwindLabel = outer_unwind
        this.tryCatchLabels = outer_try_labels
        this.returnBufferRegister = outer_return_buffer
        this.multiReturnBufferRegister = outer_multi_return_buffer
        this.arcOwned = outer_arc_owned
        this.arcCount = outer_arc_count
        this.arcMarks = outer_arc_marks
        this.arcMarkCount = outer_arc_mark_count
        this.deinitSymbols = outer_deinit_symbols
        var closure = MirInstr.make(MirOpcode.MoClosure)
        closure.dest = this.newRegister()
        closure.symbol = this.lambdaFunctions[this.lambdaFunctions.length - 1].symbolName
        this.push(closure)
        return closure.dest
    }

    buildLambdaFunction(expression: LambdaExpr, outer_function: MirFunction): MirFunction {
        var symbol_name = outer_function.symbolName + "$lambda" +
                          (string)(this.lambdaFunctions.length + 1)
        var mir = new MirFunction(symbol_name)
        mir.symbolName = symbol_name
        mir.packageName = outer_function.packageName
        mir.sourcePath = outer_function.sourcePath
        /* 保留外层已用的 vreg 区间：编号 < outer_register_count 的 vreg 属于外层
         * 函数（即"被捕获"），本层的 env 与形参从 outer_register_count 起编号，
         * 否则形参会因为编号太小被当成捕获变量去读外层栈帧（读出 0）。 */
        var outer_register_count = this.nextRegister
        /* 捕获变量必须落在**外层**函数的栈槽里：登记到外层那份 forcedSpills，
         * 否则外层会把该 vreg 分配到寄存器，闭包读到的槽永远是未写过的 0。 */
        var outer_forced_list = this.forcedSpills
        this.currentFunction = mir
        this.nextRegister = outer_register_count
        this.nextLabel = 0
        this.loops = []
        this.forcedSpills = []
        this.thisRegister = -1
        this.tryCatchLabels = []
        this.unwindLabel = this.newLabel("unwind")
        this.returnBufferRegister = -1
        this.multiReturnBufferRegister = -1
        /* 闭包体是独立函数：ARC 登记表从空开始（见 lowerLambda 的说明） */
        this.arcOwned = []
        this.arcCount = 0
        this.arcMarks = []
        this.arcMarkCount = 0
        this.deinitSymbols = new Map<int, Symbol>()
        var env_register = this.newRegister()
        mir.parameters.push(env_register)
        mir.thisRegister = -1
        for parameter in expression.parameters {
            var register = this.newRegister()
            mir.parameters.push(register)
            var parameter_symbol = this.context.nodeSymbol(parameter.nodeId)
            if parameter_symbol != nil {
                parameter_symbol.mirRegister = register
            }
            var parameter_kind = this.context.nodeType(parameter.nodeId)
            if parameter_kind != nil && parameter_kind.isFloat() {
                this.forcedSpills.push(register)
            }
            this.copyInlineParameter(register, parameter_kind, parameter_symbol)
        }
        /* 闭包按值返回内联值时，返回缓冲形参排在声明形参之后（调用点一致） */
        var lambda_type = this.context.nodeType(expression.nodeId)
        var lambda_return_type: TypeInfo = nil
        if lambda_type != nil {
            lambda_return_type = lambda_type.returnType
        }
        this.returnBufferRegister = this.beginReturnBufferParameter(mir, lambda_return_type)
        this.declaredReturnType = lambda_return_type
        var frame = new MirLambdaFrame(outer_register_count, env_register, outer_forced_list,
                                       outer_function)
        this.lambdaFrames.push(frame)
        this.lowerStatement(expression.body)
        this.lambdaFrames.remove(this.lambdaFrames.length - 1)
        this.emitLabel(this.unwindLabel)
        var ret = MirInstr.make(MirOpcode.MoReturn)
        ret.src1 = -1
        this.push(ret)
        mir.registerCount = this.nextRegister
        mir.forcedSpills = this.forcedSpills
        return mir
    }

    /* 当前所在的闭包环境（没有则 nil）。 */
    currentLambdaFrame(): MirLambdaFrame {        if this.lambdaFrames.length == 0 {
            return nil
        }
        return this.lambdaFrames[this.lambdaFrames.length - 1]
    }

    /* 被闭包捕获的外层变量：从外层栈帧的槽里读。 */
    lowerCapturedRead(register: int): int {
        var frame = this.currentLambdaFrame()
        var load = MirInstr.make(MirOpcode.MoLoadFrameVar)
        load.dest = this.newRegister()
        load.src1 = frame.envRegister
        load.intValue = stack_slot_offset(register)
        this.push(load)
        /* 被捕获变量在函数体内没有读取点：登记给死代码消除，别把它的写入删掉 */
        if frame.outerFunction != nil {
            frame.outerFunction.capturedRegisters.push(register)
        }
        /* 被捕获的变量必须留在栈槽里，否则闭包里读不到 */
        frame.outerForcedSpills.push(register)
        return load.dest
    }

    /* ---------------------------------------------------------------- 类型判定 */

    /* x is T：把"是 T 或其派生类"展开成对类 id 的逐个比较，再按位或合并。
     * 这样不需要运行期类型描述符表（对象头 [0] 只存一个类 id）。 */
    lowerIsInstance(expression: IsExpr): int {
        /* `x is Object`：任何非空对象都是 Object 实例 */
        var target_type = this.context.nodeType(expression.nodeId)
        if target_type != nil && target_type.isAny() {
            var any_object = this.lowerExpression(expression.operand)
            var non_nil = this.newRegister()
            var compare = MirInstr.make(MirOpcode.MoCompare)
            compare.dest = non_nil
            compare.src1 = any_object
            compare.src2 = this.emitConstInt(0)
            compare.intValue = MirCompareOp.McNe
            this.push(compare)
            return non_nil
        }
        /* `x is string`：字符串对象的 kind 是 Kind.String（[16]/[24]，不是类 id） */
        if target_type != nil && target_type.isStringType() {
            var string_value = this.lowerExpression(expression.operand)
            return this.emitBuiltinKindCheck(string_value, 1)
        }
        var target = this.context.nodeClass(expression.nodeId)
        var object_value = this.lowerExpression(expression.operand)
        /* `x is Object`：任何非空对象都算（所有类都隐式继承 Object，但隐式父类
         * 不在继承链里，逐类探测会全部落空；Object 甚至可能没有类信息）。 */
        var target_text = ""
        if expression.targetType != nil {
            target_text = expression.targetType.text()
        }
        if target_text == "Object" ||
           (target_text.length > 7 &&
            target_text.substring(target_text.length - 7, 7) == ".Object") {
            var object_non_nil = this.newRegister()
            var object_compare = MirInstr.make(MirOpcode.MoCompare)
            object_compare.dest = object_non_nil
            object_compare.src1 = object_value
            object_compare.src2 = this.emitConstInt(0)
            object_compare.intValue = MirCompareOp.McNe
            this.push(object_compare)
            return object_non_nil
        }
        /* string / String 这类内建类型不是类（String 甚至没有 ClassInfo），
         * 只能按对象头里的 kind 标记判定；类型名从语法树文本取。 */
        var builtin_kind_by_text = this.builtinKindOfName(target_text)
        if builtin_kind_by_text > 0 {
            /* 静态类型未知（any）时载荷可能是原始数值，不能直接解引用 */
            var operand_type = this.context.nodeType(expression.operand.nodeId)
            if operand_type != nil && operand_type.isAny() {
                return this.emitAnyKindCheck(object_value, builtin_kind_by_text)
            }
            return this.emitBuiltinKindCheck(object_value, builtin_kind_by_text)
        }
        if target == nil {
            return this.emitConstInt(0)
        }
        /* 内建容器类（Vector/Map/Set/Buffer/Array…）由运行时分配，对象头 [0] 不是
         * 类 id，而是 +16/+24 的 kind 标记；按 kind 比较才是对的。 */
        var builtin_target_kind = this.builtinKindOfName(target.name)
        if builtin_target_kind > 0 {
            return this.emitBuiltinKindCheck(object_value, builtin_target_kind)
        }
        var result = -1
        for candidate in this.context.allClasses {
            if candidate.isInterface() || candidate.isEnum() {
                continue
            }
            /* 目标是接口时按"实现了该接口"判定（类继承链里没有接口节点） */
            var matches = false
            if target.isInterface() {
                matches = candidate.satisfiesInterface(target)
            } else {
                matches = candidate.isSubclassOf(target)
            }
            if !matches {
                continue
            }
            var probe = MirInstr.make(MirOpcode.MoIsInstance)
            probe.dest = this.newRegister()
            probe.src1 = object_value
            probe.intValue = fnv1a_text(candidate.qualifiedName)
            this.push(probe)
            if result < 0 {
                result = probe.dest
            } else {
                var merged = this.newRegister()
                var combine = MirInstr.make(MirOpcode.MoBitOr)
                combine.dest = merged
                combine.src1 = result
                combine.src2 = probe.dest
                this.push(combine)
                result = merged
            }
        }
        if result < 0 {
            return this.emitConstInt(0)
        }
        return result
    }

    /* 内建容器类名 → 运行时 Kind 值（与 modules/runtime/type.y 的 Kind 一致）。
     * 类型名可能带包前缀（runtime.String），取最后一段再匹配。 */
    builtinKindOfName(class_name: string): int {
        var short_name = class_name
        var scan = class_name.length - 1
        while scan >= 0 {
            if class_name.charCodeAt(scan) == '.' {
                short_name = class_name.substring(scan + 1, class_name.length - scan - 1)
                break
            }
            scan -= 1
        }
        if short_name == "String" || short_name == "string" {
            return 1
        }
        if short_name == "Vector" || short_name == "List" {
            return 2
        }
        if short_name == "Map" {
            return 3
        }
        if short_name == "Set" {
            return 4
        }
        if short_name == "Buffer" {
            return 5
        }
        if short_name == "File" {
            return 7
        }
        if short_name == "Error" {
            return 8
        }
        if short_name == "Event" {
            return 9
        }
        if short_name == "Array" {
            return 10
        }
        return 0
    }

    /* 内建类型的 is 判定：比较对象头里的 kind 标记 */
    emitBuiltinKindCheck(value: int, kind: int): int {
        var kind_arguments: Vector<int> = []
        kind_arguments.push(value)
        kind_arguments.push(this.emitConstInt(kind))
        return this.emitRuntimeHelper("rt_is_kind", kind_arguments)
    }

    /* 静态类型未知（any）时的内建类型判定：载荷可能只是原始数值，
     * 先按堆区间判是不是对象指针（与运行时的 setAuto 一致） */
    emitAnyKindCheck(value: int, kind: int): int {
        var kind_arguments: Vector<int> = []
        kind_arguments.push(value)
        kind_arguments.push(this.emitConstInt(kind))
        return this.emitRuntimeHelper("rt_is_kind_value", kind_arguments)
    }

    /* ---------------------------------------------------------------- Map */

    /* 类型名可能带包前缀与类型实参（runtime.Map<string, int>），用子串判断 */
    isMapType(kind: TypeInfo): bool {
        if kind == nil {
            return false
        }
        /* 有类信息时按类名精确判定：名字里带 "Map" 的普通类
         * （MapLiteralExpr / MapEntryNode 之类）不是 Map 容器，
         * 否则 new 会被错降级成 rt_map_new，对象根本没有类 id。 */
        if kind.isClassType() && kind.classInfo != nil {
            return kind.classInfo.name == "Map"
        }
        return kind.name.indexOf("Map") >= 0
    }

    /* Set<T>：与 Map 同一套哈希表布局（值只存在键槽） */
    isSetType(kind: TypeInfo): bool {
        if kind == nil || !kind.isClassType() || kind.classInfo == nil {
            return false
        }
        return kind.classInfo.name == "Set"
    }

    /* new Map<K, V>()：交给运行时建空表（cap = 0，首次写入时倍增分配）。
     * 以前内联成固定 4096 槽、以 0 为空槽标记，与 Map 类方法（-1 空槽、
     * 动态容量）不兼容，自举时运行时的 set/has 全部失效。 */
    lowerNewMap(expression: NewExpr): int {
        this.usesMap = true
        var new_arguments: Vector<int> = []
        return this.emitRuntimeHelper("rt_map_new", new_arguments)
    }

    /* Map 的 set / get / has：转成运行时函数调用（哈希表规则只有运行时一份）。
     * 返回 -1 表示不是这三种方法，调用方继续走普通方法调用。 */
    lowerMapCall(expression: CallExpr, member: MemberExpr): int {
        if member.memberName == "set" && expression.arguments.length >= 2 {
            return this.lowerMapSet(expression, member)
        }
        if member.memberName == "get" && expression.arguments.length >= 1 {
            return this.lowerMapLookup(expression, member, false)
        }
        if member.memberName == "has" && expression.arguments.length >= 1 {
            return this.lowerMapLookup(expression, member, true)
        }
        if member.memberName == "delete" && expression.arguments.length >= 1 {
            return this.lowerMapDelete(expression, member)
        }
        return -1
    }

    /* m.delete(k)：走 rt_map_delete（键按原始值 + tag 传，和 get/has 一致） */
    lowerMapDelete(expression: CallExpr, member: MemberExpr): int {
        this.usesMap = true
        var map_value = this.lowerExpression(member.receiver)
        var key_argument = expression.arguments[0].value
        var key_value = this.lowerExpression(key_argument)
        var delete_arguments: Vector<int> = []
        delete_arguments.push(map_value)
        delete_arguments.push(key_value)
        this.appendTagArgument(delete_arguments,
                               this.element_tag(this.context.nodeType(key_argument.nodeId)))
        return this.emitRuntimeHelper("rt_map_delete", delete_arguments)
    }

    /* m.set(k, v) / m[k] = v */
    lowerMapSet(expression: CallExpr, member: MemberExpr): int {
        this.usesMap = true
        var map_value = this.lowerExpression(member.receiver)
        return this.emitMapSetCall(map_value,
                                   expression.arguments[0].value,
                                   expression.arguments[1].value)
    }

    /* m.get(k) / m.has(k)：is_lookup 为真表示 has（返回 0/1） */
    lowerMapLookup(expression: CallExpr, member: MemberExpr, is_lookup: bool): int {
        this.usesMap = true
        var map_value = this.lowerExpression(member.receiver)
        var key_argument = expression.arguments[0].value
        var key_value = this.lowerExpression(key_argument)
        var set_arguments: Vector<int> = []
        set_arguments.push(map_value)
        set_arguments.push(key_value)
        this.appendTagArgument(set_arguments,
                               this.element_tag(this.context.nodeType(key_argument.nodeId)))
        if is_lookup {
            return this.emitRuntimeHelper("rt_map_has", set_arguments)
        }
        return this.emitRuntimeHelper("rt_map_get", set_arguments)
    }

    /* 把 (map, key, value) 三个实参 + 两个标签打包成 rt_map_set 调用 */
    emitMapSetCall(map_value: int, key_argument: ExprNode, value_argument: ExprNode): int {
        var key_value = this.lowerExpression(key_argument)
        var value_value = this.lowerExpression(value_argument)
        var set_arguments: Vector<int> = []
        set_arguments.push(map_value)
        set_arguments.push(key_value)
        set_arguments.push(value_value)
        this.appendTagArgument(set_arguments,
                               this.element_tag(this.context.nodeType(key_argument.nodeId)))
        this.appendTagArgument(set_arguments,
                               this.element_tag(this.context.nodeType(value_argument.nodeId)))
        var set_result = this.emitRuntimeHelper("rt_map_set", set_arguments)
        /* 键/值的新建临时量：运行时已经把计数 retain 进表，这里归还临时那份 */
        if this.ownsResult(key_argument) {
            this.emitReleaseRegister(key_value)
        }
        if this.ownsResult(value_argument) {
            this.emitReleaseRegister(value_value)
        }
        return set_result
    }

    /* ---------------------------------------------------------------- String */

    /* 字符串接收者判定：内建 string 的类型名是小写 "string"，
     * 显式写成 String / runtime.String 时名字里带 "String"，两种都算。 */
    isStringLikeType(kind: TypeInfo): bool {
        if kind == nil {
            return false
        }
        if kind.isStringType() {
            return true
        }
        /* 同上：带类信息时只认 runtime.String，避免把 StringBuilder
         * 之类名字带 String 的普通类当成字符串接收者。 */
        if kind.isClassType() && kind.classInfo != nil {
            return kind.classInfo.name == "String"
        }
        return kind.name.indexOf("String") >= 0
    }

    /* String 方法分派：命中返回 dest vreg，未命中返回 -1（调用方走普通方法调用）。
     * 语义层已把成员解析到 runtime.String 的方法上，这里按方法名内联成后端专用
     * 指令，避免编译 runtime.String 的方法体（它依赖 ARC/装箱/指针运算）。 */
    lowerStringCall(expression: CallExpr, member: MemberExpr): int {
        var method_name = member.memberName
        var argument_count = expression.arguments.length
        if argument_count == 1 {
            var unary_opcode = string_unary_opcode(method_name)
            if unary_opcode > 0 {
                return this.lowerStringUnary(expression, member, unary_opcode)
            }
            if method_name == "contains" {
                return this.lowerStringContains(expression, member)
            }
            if method_name == "charCodeAt" {
                return this.lowerStringCharCodeAt(expression, member)
            }
            if method_name == "split" {
                return this.lowerStringSplit(expression, member)
            }
        }
        if argument_count == 2 && method_name == "substring" {
            return this.lowerStringSubstring(expression, member)
        }
        if argument_count == 0 {
            if method_name == "cstr" {
                /* cstr()：直接读数据指针（+48），与 String.cstr 一致 */
                return this.emitFieldRead(this.lowerExpression(member.receiver), 48)
            }
            if method_name == "length" {
                return this.emitFieldRead(this.lowerExpression(member.receiver), 32)
            }
            if method_name == "trim" {
                return this.lowerStringTransform(member, MirOpcode.MoStringTrim, 2)
            }
            if method_name == "toUpper" || method_name == "toUpperCase" {
                return this.lowerStringTransform(member, MirOpcode.MoStringToUpper, 1)
            }
            if method_name == "toLower" || method_name == "toLowerCase" {
                return this.lowerStringTransform(member, MirOpcode.MoStringToLower, 1)
            }
        }
        return -1
    }

    /* 读对象字段（String 的 kind/len/cap/data 都在固定偏移） */
    emitFieldRead(base_register: int, offset: int): int {
        var dest = this.newRegister()
        var load = MirInstr.make(MirOpcode.MoLoadField)
        load.dest = dest
        load.src1 = base_register
        load.intValue = offset
        this.push(load)
        return dest
    }

    /* 生成一条 dest = src1.m(src2) 形式的后端指令 */
    emitStringPair(opcode: int, receiver: int, argument: int): int {
        var dest = this.newRegister()
        var instr = MirInstr.make(opcode)
        instr.dest = dest
        instr.src1 = receiver
        instr.src2 = argument
        this.push(instr)
        return dest
    }

    /* 一元字符串方法（相等/前后缀/子串位置）：实参只有一个字符串 */
    lowerStringUnary(expression: CallExpr, member: MemberExpr, opcode: int): int {
        var receiver = this.lowerExpression(member.receiver)
        var argument = this.lowerExpression(expression.arguments[0].value)
        return this.emitStringPair(opcode, receiver, argument)
    }

    /* contains(s)：等价于 indexOf(s) >= 0 */
    lowerStringContains(expression: CallExpr, member: MemberExpr): int {
        var position = this.lowerStringUnary(expression, member, MirOpcode.MoStringIndexOf)
        var zero = this.emitConstInt(0)
        var dest = this.newRegister()
        var compare = MirInstr.make(MirOpcode.MoCompare)
        compare.dest = dest
        compare.src1 = position
        compare.src2 = zero
        compare.intValue = MirCompareOp.McGe
        this.push(compare)
        return dest
    }

    /* charCodeAt(i)：第 i 个字节（越界 -1） */
    lowerStringCharCodeAt(expression: CallExpr, member: MemberExpr): int {
        var receiver = this.lowerExpression(member.receiver)
        var index_value = this.lowerExpression(expression.arguments[0].value)
        return this.emitStringPair(MirOpcode.MoStringCharCodeAt, receiver, index_value)
    }

    /* substring(start, len)：与 runtime.String.substring 一致，第二参是长度；
     * 后端需要两个暂存槽跨 calloc/memcpy 保存裁剪后的起点与长度。 */
    lowerStringSubstring(expression: CallExpr, member: MemberExpr): int {
        var receiver = this.lowerExpression(member.receiver)
        var start_value = this.lowerExpression(expression.arguments[0].value)
        var length_value = this.lowerExpression(expression.arguments[1].value)
        var dest = this.newRegister()
        var instr = MirInstr.make(MirOpcode.MoStringSubstring)
        instr.dest = dest
        instr.src1 = receiver
        instr.src2 = start_value
        var scratch: Vector<int> = []
        scratch.push(length_value)
        scratch.push(this.newRegister())
        scratch.push(this.newRegister())
        instr.arguments = scratch
        this.push(instr)
        return dest
    }

    /* trim / toUpper / toLower：形状相同，只是暂存槽数量不同 */
    lowerStringTransform(member: MemberExpr, opcode: int, scratch_count: int): int {
        var receiver = this.lowerExpression(member.receiver)
        var dest = this.newRegister()
        var instr = MirInstr.make(opcode)
        instr.dest = dest
        instr.src1 = receiver
        var scratch: Vector<int> = []
        var index = 0
        while index < scratch_count {
            scratch.push(this.newRegister())
            index += 1
        }
        instr.arguments = scratch
        this.push(instr)
        return dest
    }

    /* split(sep)：返回 Vector<string>，需要四个暂存槽（下标/段首/新段/段长度） */
    lowerStringSplit(expression: CallExpr, member: MemberExpr): int {
        var receiver = this.lowerExpression(member.receiver)
        var separator = this.lowerExpression(expression.arguments[0].value)
        var dest = this.newRegister()
        var instr = MirInstr.make(MirOpcode.MoStringSplit)
        instr.dest = dest
        instr.src1 = receiver
        instr.src2 = separator
        var scratch: Vector<int> = []
        scratch.push(this.newRegister())
        scratch.push(this.newRegister())
        scratch.push(this.newRegister())
        scratch.push(this.newRegister())
        instr.arguments = scratch
        this.push(instr)
        return dest
    }

    /* 读字段：base.offset */
    lowerMemberRead(member: MemberExpr): int {
        /* 枚举成员（TokenKind.TtString）：语义阶段已折叠成编译期常量 */
        if this.context.isNodeConstant(member.nodeId) {
            return this.emitConstInt(this.context.nodeConstant(member.nodeId))
        }
        /* 原生数组的内部字段：长度 32 / 容量 40 / 数据指针 48 / 元素宽度 56 / 标签 64 */
        var native_type = this.context.nodeType(member.receiver.nodeId)
        if native_type != nil && native_type.isNativeArray() {
            /* 定长数组没有对象头：长度由类型静态确定，数据指针就是它的值本身 */
            if this.isInlineArrayType(native_type) {
                if member.memberName == "length" || member.memberName == "cap" {
                    return this.emitConstInt(native_type.fixedLength)
                }
                if member.memberName == "data" {
                    return this.lowerExpression(member.receiver)
                }
            }
            var offset = this.nativeMemberOffset(member.memberName)
            if offset >= 0 {
                var native_target = this.lowerExpression(member.receiver)
                var native_dest = this.newRegister()
                var native_load = MirInstr.make(MirOpcode.MoLoadField)
                native_load.dest = native_dest
                native_load.src1 = native_target
                native_load.intValue = offset
                this.push(native_load)
                return native_dest
            }
        }
        /* .length：String 与 Vector 的长度字段都在 +32 */
        if member.memberName == "length" {
            var length_target = this.lowerExpression(member.receiver)
            var length_dest = this.newRegister()
            var load_length = MirInstr.make(MirOpcode.MoLoadField)
            load_length.dest = length_dest
            load_length.src1 = length_target
            load_length.intValue = 32
            this.push(load_length)
            return length_dest
        }
        var member_symbol = this.context.nodeSymbol(member.nodeId)
        if member_symbol == nil {
            this.backendError(member, "MIR 无法解析成员 '" + member.memberName + "'")
            return this.emitConstInt(0)
        }
        /* 属性访问器：语义层把属性读绑到 getter 方法符号上，这里按方法调用发射 */
        if member_symbol.kind == SymbolKind.SkMethod && member_symbol.ownerClass != nil {
            var getter_receiver = this.lowerExpression(member.receiver)
            var getter_arguments: Vector<int> = []
            getter_arguments.push(getter_receiver)
            var getter_call = MirInstr.make(MirOpcode.MoCallMethod)
            getter_call.dest = this.newRegister()
            /* getter 也可能按值返回内联值：同样由调用方提供返回缓冲 */
            var getter_buffer = this.attachInlineReturnBuffer(getter_arguments,
                                                              this.symbolReturnType(member_symbol))
            getter_call.arguments = getter_arguments
            getter_call.symbol = mir_method_symbol(member_symbol.ownerClass.packageName,
                                                   member_symbol.ownerClass.name,
                                                   mir_accessor_method_name(member_symbol))
            this.push(getter_call)
            this.requestedSymbols.push(member_symbol)
            if getter_buffer >= 0 {
                return getter_buffer
            }
            return getter_call.dest
        }
        var field: FieldInfo = nil
        if member_symbol.ownerClass != nil {
            field = member_symbol.ownerClass.findField(member_symbol.name)
        }
        /* POD 结构体字段：按 C 布局偏移与字段真实宽度读（接收者可以是一个值，
         * 也可以是指向结构体的 Ptr<Struct>，两者的值都是结构体首地址）。 */
        var pod_owner = this.podStructOf(this.context.nodeType(member.receiver.nodeId))
        if pod_owner != nil {
            var pod_field = pod_owner.findField(member.memberName)
            if pod_field != nil && pod_field.offset >= 0 {
                var pod_base = this.lowerExpression(member.receiver)
                var pod_dest = this.newRegister()
                this.emitPodFieldLoad(pod_dest, pod_base, pod_field)
                return pod_dest
            }
        }
        if field == nil || field.offset < 0 {
            this.backendError(member, "MIR 暂不支持该成员读取：'" + member.memberName + "'")
            return this.emitConstInt(0)
        }
        var base = this.lowerExpression(member.receiver)
        var dest = this.newRegister()
        var load = MirInstr.make(MirOpcode.MoLoadField)
        load.dest = dest
        load.src1 = base
        load.intValue = field.offset
        this.push(load)
        /* 浮点字段必须留在栈槽：浮点运算与打印都按栈槽取双精度值，
         * 若被分配到通用寄存器，后续 SSE 指令读到的是未写过的槽。 */
        var field_value_type = this.context.nodeType(member.nodeId)
        if field_value_type != nil && field_value_type.isFloat() {
            this.forcedSpills.push(dest)
        }
        return dest
    }

    /* 原生数组成员偏移：length/cap/data/esz/etag，其余返回 -1。 */
    nativeMemberOffset(member_name: string): int {
        return this.containerFieldOffset(member_name)
    }

    /* 容器对象的固定字段偏移（原生数组与 Array/Vector/Buffer 共用同一套布局）。 */
    containerFieldOffset(member_name: string): int {
        if member_name == "length" {
            return 32
        }
        if member_name == "cap" {
            return 40
        }
        if member_name == "data" {
            return 48
        }
        if member_name == "esz" {
            return 56
        }
        if member_name == "etag" {
            return 64
        }
        return -1
    }

    /* 属性写入用的方法符号：同名 setter 优先；没有 setter 时沿用原符号。 */
    resolveSetterSymbol(symbol: Symbol): Symbol {
        if symbol == nil || symbol.ownerClass == nil {
            return symbol
        }
        var methods = symbol.ownerClass.findMethods(symbol.name)
        var index = 0
        while index < methods.length {
            if methods[index].accessorKind == AccessorKind.AkSetter {
                return methods[index].symbol
            }
            index += 1
        }
        return symbol
    }

    /* 指针下标的元素地址：base + index * element_size */
    pointerIndexAddress(base: int, index: int, element_size: int): int {
        var scaled = index
        if element_size > 1 {
            var shifted = this.newRegister()
            var shift = MirInstr.make(MirOpcode.MoShl)
            shift.dest = shifted
            shift.src1 = index
            shift.src2 = this.emitConstInt(element_shift(element_size))
            this.push(shift)
            scaled = shifted
        }
        return this.emitBinary(MirOpcode.MoAdd, base, scaled)
    }

    /* 指针下标 p[i]：地址 = base + i*sizeof(T)，按元素真实宽度读写。
     * is_store 为真时写 value，否则读进 dest。 */
    lowerPointerIndex(dest: int, base: int, index: int, element_type: TypeInfo,
                      is_store: bool, value: int): int {
        var element_size = native_element_size(element_type)
        /* 元素本身是内联值（POD 结构体 / 定长数组）：下标的结果是元素的地址，
         * 读写都按字节整体拷贝，不能用 8 字节的指针语义。 */
        if this.isInlineValueType(element_type) {
            var inline_address = this.pointerIndexAddress(base, index, element_size)
            if is_store {
                var inline_copy = MirInstr.make(MirOpcode.MoCopyBytes)
                inline_copy.src1 = inline_address
                inline_copy.src2 = value
                inline_copy.intValue = element_size
                this.push(inline_copy)
                return value
            }
            var address_move = MirInstr.make(MirOpcode.MoMove)
            address_move.dest = dest
            address_move.src1 = inline_address
            this.push(address_move)
            return dest
        }
        var scaled = index
        if element_size > 1 {
            var shifted = this.newRegister()
            var shift = MirInstr.make(MirOpcode.MoShl)
            shift.dest = shifted
            shift.src1 = index
            shift.src2 = this.emitConstInt(element_shift(element_size))
            this.push(shift)
            scaled = shifted
        }
        var address = this.emitBinary(MirOpcode.MoAdd, base, scaled)
        if is_store {
            var store = MirInstr.make(MirOpcode.MoStoreIndirect)
            if element_size == 1 {
                store = MirInstr.make(MirOpcode.MoStoreIndirectByte)
            } else if element_size == 2 {
                store = MirInstr.make(MirOpcode.MoStoreIndirectWord)
            } else if element_size == 4 {
                store = MirInstr.make(MirOpcode.MoStoreIndirectDword)
            }
            store.src1 = address
            store.src2 = value
            this.push(store)
            return value
        }
        var load = MirInstr.make(MirOpcode.MoLoadIndirect)
        if element_size == 1 {
            load = MirInstr.make(MirOpcode.MoLoadIndirectByte)
        } else if element_size == 2 {
            load = MirInstr.make(MirOpcode.MoLoadIndirectWord)
        } else if element_size == 4 {
            load = MirInstr.make(MirOpcode.MoLoadIndirectDword)
        }
        load.dest = dest
        load.src1 = address
        this.push(load)
        return dest
    }

    /* 写字段：base.offset = value */
    lowerFieldWrite(member: MemberExpr, value: int, value_expr: ExprNode): int {
        var member_symbol = this.context.nodeSymbol(member.nodeId)
        /* 属性访问器：语义层把属性写绑到 setter 方法符号上，按方法调用发射。
         * 简单赋值 `o.p = v` 时语义层绑定的是同名 getter（属性只有一个符号），
         * 这里换成本类的 setter；复合赋值 `o.p += v` 的读阶段用的是 getter，
         * 写阶段必须换成 setter，否则会把值当成多余实参传给 getter。 */
        if member_symbol != nil && member_symbol.kind == SymbolKind.SkMethod &&
           member_symbol.ownerClass != nil {
            var write_symbol = this.resolveSetterSymbol(member_symbol)
            var setter_receiver = this.lowerExpression(member.receiver)
            var setter_arguments: Vector<int> = []
            setter_arguments.push(setter_receiver)
            setter_arguments.push(value)
            var setter_call = MirInstr.make(MirOpcode.MoCallMethod)
            setter_call.dest = this.newRegister()
            setter_call.arguments = setter_arguments
            setter_call.symbol = mir_method_symbol(write_symbol.ownerClass.packageName,
                                                   write_symbol.ownerClass.name,
                                                   mir_accessor_method_name(write_symbol))
            this.push(setter_call)
            this.requestedSymbols.push(write_symbol)
            return value
        }
        if member_symbol == nil {
            /* 容器/原生数组的内部字段（length/cap/data/esz/etag）没有符号，
             * 语义层只把它们当作 int 属性；这里按固定偏移写入。 */
            var container_target = this.context.nodeType(member.receiver.nodeId)
            var container_offset = this.containerFieldOffset(member.memberName)
            if container_offset >= 0 && container_target != nil &&
               (container_target.isNativeArray() || container_target.isClassType()) {
                var container_base = this.lowerExpression(member.receiver)
                var container_store = MirInstr.make(MirOpcode.MoStoreField)
                container_store.src1 = container_base
                container_store.src2 = value
                container_store.intValue = container_offset
                this.push(container_store)
                return value
            }
            this.backendError(member, "MIR 无法解析成员 '" + member.memberName + "'")
            return value
        }
        var field: FieldInfo = nil
        if member_symbol.ownerClass != nil {
            field = member_symbol.ownerClass.findField(member_symbol.name)
        }
        /* POD 结构体字段写入：C 布局偏移 + 字段真实宽度 */
        var pod_write_owner = this.podStructOf(this.context.nodeType(member.receiver.nodeId))
        if pod_write_owner != nil {
            var pod_write_field = pod_write_owner.findField(member.memberName)
            if pod_write_field != nil && pod_write_field.offset >= 0 {
                var pod_write_base = this.lowerExpression(member.receiver)
                if this.isInlineArrayType(pod_write_field.type) {
                    this.emitPodArrayFieldStore(pod_write_base, pod_write_field, value, value_expr)
                    return value
                }
                this.emitPodFieldStore(pod_write_base, pod_write_field, value)
                return value
            }
        }
        if field == nil || field.offset < 0 {
            this.backendError(member, "MIR 暂不支持该字段写入：'" + member.memberName + "'")
            return value
        }
        var base = this.lowerExpression(member.receiver)
        if this.isArcType(field.type) {
            /* 字段是持有者：先读旧值，retain 新值，写入后放掉旧值。
             * 先 retain 后 release 保证 obj.f = obj.f 这类自赋值安全。 */
            var old_field_value = this.newRegister()
            var load_old_field = MirInstr.make(MirOpcode.MoLoadField)
            load_old_field.dest = old_field_value
            load_old_field.src1 = base
            load_old_field.intValue = field.offset
            this.push(load_old_field)
            this.emitRetainRegister(value)
            var arc_store = MirInstr.make(MirOpcode.MoStoreField)
            arc_store.src1 = base
            arc_store.src2 = value
            arc_store.intValue = field.offset
            this.push(arc_store)
            this.emitReleaseRegister(old_field_value)
            if this.ownsResult(value_expr) {
                this.emitReleaseRegister(value)
            }
            return value
        }
        var store = MirInstr.make(MirOpcode.MoStoreField)
        store.src1 = base
        store.src2 = value
        store.intValue = field.offset
        this.push(store)
        return value
    }

    lowerCall(expression: CallExpr): int {
        var callee = expression.callee
        if callee is SuperExpr {
            return this.lowerSuperCall(expression)
        }
        if callee is MemberExpr {
            return this.lowerMethodCall(expression, callee as MemberExpr)
        }
        /* print / println：编译器内建输出（直接走 C 运行时的 puts/putchar），
         * 这样不依赖 modules/runtime 的 String/Vector 实现也能看到输出。 */
        if callee is IdentifierExpr {
            var builtin_name = (callee as IdentifierExpr).name
            if builtin_name == "print" || builtin_name == "println" {
                return this.lowerBuiltinPrint(expression, builtin_name)
            }
        }
        if !(callee is IdentifierExpr) {
            this.backendError(expression, "MIR 暂不支持该调用形式（仅支持直接函数调用）")
            return this.emitConstInt(0)
        }
        /* 运行时闭包调用内建：rt_invoke0(闭包) / rt_invoke1(闭包, 参数) */
        if callee is IdentifierExpr {
            var closure_call_name = (callee as IdentifierExpr).name
            if closure_call_name == "rt_mem_fnaddr" {
                return this.lowerFunctionAddress(expression)
            }
            /* rt_mem_as_string(p)：把裸内存按 String 对象解释，按位直通即可。
             * 老编译器把它当内建原语内联；modules/runtime 里那份函数体只有
             * `return nil`（占位），y2 若真的去调用，runtime 里所有字符串比较、
             * 打印、Map 键比较都会拿到 nil 然后崩。 */
            if closure_call_name == "rt_mem_as_string" {
                if expression.arguments.length > 0 {
                    return this.lowerExpression(expression.arguments[0].value)
                }
                return this.emitConstInt(0)
            }
            /* rt_alloc / rt_free 不能再改写成 CRT 的 malloc/free：
             * 对象块已经统一由运行时分配器（rt_obj_alloc/rt_alloc）给出，
             * 数据缓冲与容器扩容也必须落在同一个堆里，否则 realloc/free
             * 作用在别人的块上会直接踩坏堆。这里不做替换，按普通运行时调用处理。 */
            if closure_call_name == "rt_invoke0" || closure_call_name == "rt_invoke1" {
                var invoke_arguments: Vector<int> = []
                var invoke_fresh: Vector<int> = []
                for invoke_argument in expression.arguments {
                    var invoke_value = this.lowerExpression(invoke_argument.value)
                    if this.ownsResult(invoke_argument.value) {
                        invoke_fresh.push(invoke_value)
                    }
                    invoke_arguments.push(invoke_value)
                }
                var invoke = MirInstr.make(MirOpcode.MoCallIndirect)
                invoke.dest = this.newRegister()
                invoke.arguments = invoke_arguments
                this.push(invoke)
                this.releaseFreshRegisters(invoke_fresh)
                return invoke.dest
            }
        }
        var callee_symbol = this.context.nodeSymbol(callee.nodeId)
        if callee_symbol == nil {
            this.backendError(callee, "未解析的调用目标")
            return this.emitConstInt(0)
        }
        /* 闭包值调用：闭包对象本身作为隐含第 0 个实参（与运行时的调用约定一致） */
        if callee_symbol.type != nil && callee_symbol.type.isFunction() &&
           callee_symbol.kind != SymbolKind.SkFunction {
            var closure_value = this.lowerIdentifier(callee as IdentifierExpr)
            var closure_arguments: Vector<int> = []
            var closure_fresh: Vector<int> = []
            closure_arguments.push(closure_value)
            for closure_argument in expression.arguments {
                var closure_argument_value = this.lowerExpression(closure_argument.value)
                if this.ownsResult(closure_argument.value) {
                    closure_fresh.push(closure_argument_value)
                }
                closure_arguments.push(closure_argument_value)
            }
            var indirect = MirInstr.make(MirOpcode.MoCallIndirect)
            indirect.dest = this.newRegister()
            /* 返回内联值时返回缓冲紧跟在闭包实参之后 */
            var closure_buffer = this.attachInlineReturnBuffer(closure_arguments,
                                                               this.symbolReturnType(callee_symbol))
            indirect.arguments = closure_arguments
            this.push(indirect)
            this.releaseFreshRegisters(closure_fresh)
            this.emitExceptionCheck()
            if closure_buffer >= 0 {
                return closure_buffer
            }
            return indirect.dest
        }
        return this.emitFunctionCall(expression, callee_symbol)
    }

    /* super(...)：调用父类构造，this 作为隐含第 0 个实参。 */
    lowerSuperCall(expression: CallExpr): int {
        var base: ClassInfo = nil
        if this.ownerClass != nil {
            base = this.ownerClass.baseClass
        }
        if base == nil {
            this.backendError(expression, "super(...) 找不到父类")
            return this.emitConstInt(0)
        }
        var constructor = base.findConstructor()
        if constructor == nil {
            /* 父类没有构造函数（例如直接继承 Object 且显式写了 super()）：等价空操作 */
            return this.emitConstInt(0)
        }
        var arguments: Vector<int> = []
        var fresh_arguments: Vector<int> = []
        arguments.push(this.thisRegister)
        var super_arguments: Vector<int> = this.lowerCallArguments(expression.arguments,
                                                                    constructor.symbol, false,
                                                                    fresh_arguments)
        for super_argument in super_arguments {
            arguments.push(super_argument)
        }
        var call = MirInstr.make(MirOpcode.MoCallMethod)
        call.dest = this.newRegister()
        call.arguments = arguments
        call.symbol = mir_method_symbol(base.packageName, base.name, "init")
        this.push(call)
        this.releaseFreshRegisters(fresh_arguments)
        this.emitExceptionCheck()
        if constructor != nil {
            this.requestedSymbols.push(constructor.symbol)
        }
        return call.dest
    }

    /* rt_mem_fnaddr(顶层函数名)：取函数地址（线程入口等场景需要裸函数指针）。 */
    lowerFunctionAddress(expression: CallExpr): int {
        var instruction = MirInstr.make(MirOpcode.MoFunctionAddress)
        instruction.dest = this.newRegister()
        if expression.arguments.length > 0 {
            var target_symbol = this.context.nodeSymbol(expression.arguments[0].value.nodeId)
            if target_symbol != nil {
                instruction.symbol = mir_function_symbol_of(target_symbol)
                this.requestedSymbols.push(target_symbol)
            }
        }
        this.push(instruction)
        return instruction.dest
    }

    /* 实参求值：形参类型是定长数组而实参写成字面量时，按内联缓冲构造
     * （否则字面量会变成 Vector 对象，被调方按值拷贝会读到对象头）。 */
    lowerArgumentValue(value_expression: ExprNode, expected_type: TypeInfo): int {
        if expected_type != nil && this.isInlineArrayType(expected_type) &&
           value_expression is ArrayLiteralExpr {
            return this.lowerInlineArrayLiteral(value_expression as ArrayLiteralExpr,
                                                expected_type)
        }
        return this.lowerExpression(value_expression)
    }

    /* 定长数组（int[N]、栈上内联缓冲）没有对象头：调用 Array/Vector 的成员方法
     * 之前，先按同样的元素宽度造一个动态数组（对象头 + 紧凑数据），
     * 方法在临时数组上执行，语义一致。 */
    materializeInlineArray(receiver: int, receiver_type: TypeInfo): int {
        var count = receiver_type.fixedLength
        var element_type = receiver_type.elementType
        var element_size = native_element_size(element_type)
        var array_dest = this.newRegister()
        var create = MirInstr.make(MirOpcode.MoNewArray)
        create.dest = array_dest
        create.src1 = this.emitConstInt(count)
        create.intValue = element_size
        create.src2 = this.emitConstInt(this.element_tag(element_type))
        this.push(create)
        var index = 0
        while index < count {
            var element_dest = this.newRegister()
            var element_value = this.lowerPointerIndex(element_dest, receiver,
                                                       this.emitConstInt(index),
                                                       element_type, false, -1)
            var store = MirInstr.make(MirOpcode.MoArrayStore)
            store.src1 = array_dest
            store.src2 = this.emitConstInt(index)
            var store_arguments: Vector<int> = []
            store_arguments.push(element_value)
            store.arguments = store_arguments
            store.intValue = element_size
            this.push(store)
            index += 1
        }
        return array_dest
    }

    /* 方法调用接收者：定长数组要先装箱成临时 Vector 才能走容器方法 */
    lowerMethodReceiver(member: MemberExpr): int {
        var receiver_type = this.context.nodeType(member.receiver.nodeId)
        if this.isInlineArrayType(receiver_type) {
            return this.materializeInlineArray(this.lowerExpression(member.receiver), receiver_type)
        }
        return this.lowerExpression(member.receiver)
    }

    /* math 里的纯浮点函数：x64 上改写成内建符号，后端直接展开成 SSE 指令
     * （sqrt/fabs/floor/ceil/round/clamp 是单条指令；exp/log/sin/cos 是
     * 「硬件指令 + 多项式」的整段内联，无函数调用）。其余架构保留调用
     * modules/math 的 YI 实现——那些后端还没有浮点算术。
     * 返回空串表示"不替换"。 */
    hardwareIntrinsicSymbol(callee_symbol: Symbol, arguments: Vector<int>): string {
        if this.context.target == nil || this.context.target.arch != "x64" {
            return ""
        }
        if callee_symbol.packageName != "math" || callee_symbol.type == nil ||
           !callee_symbol.type.isFunction() {
            return ""
        }
        var parameter_types = callee_symbol.type.parameterTypes
        if parameter_types.length == 0 || parameter_types.length != arguments.length {
            return ""
        }
        var index = 0
        while index < parameter_types.length {
            if !parameter_types[index].isFloat() {
                return ""
            }
            index += 1
        }
        var name = callee_symbol.name
        if name == "sqrt" {
            return "__builtin_sqrt"
        }
        if name == "exp" {
            return "__builtin_exp"
        }
        if name == "log" {
            return "__builtin_log"
        }
        if name == "sin" {
            return "__builtin_sin"
        }
        if name == "cos" {
            return "__builtin_cos"
        }
        if name == "fabs" {
            return "__builtin_fabs"
        }
        if name == "floor" {
            return "__builtin_floor"
        }
        if name == "ceil" {
            return "__builtin_ceil"
        }
        if name == "round" {
            return "__builtin_round"
        }
        if name == "clamp" && parameter_types.length == 3 {
            return "__builtin_clamp"
        }
        return ""
    }

    /* 函数/方法调用实参准备（两种调用共用）：
     * 实参求值 → 命名/位置就位 → 可变参数打包 → 缺省值补齐。
     * 返回按形参顺序排好的实参寄存器；fresh_arguments 收集调用后要归还计数的
     * 新建实参。方法调用由调用方在结果前再拼上接收者。 */
    lowerCallArguments(call_arguments: Vector<ArgumentNode>, callee_symbol: Symbol,
                       callee_is_extern: bool, fresh_arguments: Vector<int>): Vector<int> {
        var arguments: Vector<int> = []
        var callee_declaration = callee_symbol.declaration
        var parameter_nodes: Vector<ParameterNode> = []
        if !callee_is_extern && callee_declaration != nil &&
           callee_declaration is FunctionDeclNode {
            parameter_nodes = (callee_declaration as FunctionDeclNode).parameters
        }
        /* 实参按"命名实参优先、其余顺序填充未占用的形参位置"就位 */
        var assigned: Map<int, int> = new Map<int, int>()
        var callee_result_may_alias = false
        if callee_symbol.type != nil && callee_symbol.type.returnType != nil {
            var callee_return = callee_symbol.type.returnType
            callee_result_may_alias = callee_return.isTypeParameter() || callee_return.isAny()
        }
        var variadic_index = -1
        var variadic_probe = 0
        while variadic_probe < parameter_nodes.length {
            if parameter_nodes[variadic_probe].isVariadic {
                variadic_index = variadic_probe
            }
            variadic_probe += 1
        }
        /* 可变参数的元素类型（string 时，数值实参要按 toString 转文本） */
        var variadic_element_type: TypeInfo = nil
        if variadic_index >= 0 {
            variadic_element_type = this.context.nodeType(parameter_nodes[variadic_index].nodeId)
        }
        /* 可变参数：从可变位置起的实参打包成一个 Vector 传进去 */
        var variadic_values: Vector<int> = []
        var positional = 0
        for argument in call_arguments {
            /* 先定"实参 → 形参"的对应关系，再按形参类型构造实参：定长数组字面量
             * 必须按内联缓冲构造，否则会被当成 Vector 对象按值拷贝/传递。 */
            var target = -1
            if argument.name.length > 0 {
                var probe = 0
                while probe < parameter_nodes.length {
                    if parameter_nodes[probe].name == argument.name {
                        target = probe
                    }
                    probe += 1
                }
            } else {
                while positional < parameter_nodes.length && assigned.has(positional) {
                    positional += 1
                }
                /* 可变参数位置不吃单个实参：从它起的都进打包 Vector */
                if positional < parameter_nodes.length &&
                   (variadic_index < 0 || positional < variadic_index) {
                    target = positional
                    positional += 1
                }
            }
            var expected_type: TypeInfo = nil
            if target >= 0 {
                expected_type = this.context.nodeType(parameter_nodes[target].nodeId)
            }
            var argument_value = this.lowerArgumentValue(argument.value, expected_type)
            /* 新建实参的计数在调用结束后归还（被调方只借用；要持有会自己 retain）。
             * 例外：返回类型是类型参数 / any 的被调方可能把实参原样返回
             * （erase 后的泛型容器取元素、id 函数），此时归还计数会让
             * 返回值变成悬垂指针，宁可少归还（泄漏）也不能踩内存。 */
            if this.ownsResult(argument.value) && !callee_result_may_alias {
                fresh_arguments.push(argument_value)
            }
            /* 外部函数（C ABI）需要 C 字符串指针：String 对象的 data 在 +48 */
            if callee_is_extern {
                var argument_type = this.context.nodeType(argument.value.nodeId)
                if argument_type != nil && argument_type.isStringType() {
                    var data_register = this.newRegister()
                    var load_data = MirInstr.make(MirOpcode.MoLoadField)
                    load_data.dest = data_register
                    load_data.src1 = argument_value
                    load_data.intValue = 48
                    this.push(load_data)
                    argument_value = data_register
                }
            }
            if target < 0 {
                /* 找不到对应形参（外部函数或可变参数）：按出现顺序追加 */
                if variadic_index >= 0 {
                    var packed_value = argument_value
                    if variadic_element_type != nil && variadic_element_type.isStringType() {
                        var packed_type = this.context.nodeType(argument.value.nodeId)
                        if packed_type == nil || !packed_type.isStringType() {
                            packed_value = this.emitTextValueFrom(argument_value, packed_type)
                            fresh_arguments.push(packed_value)
                        }
                    }
                    variadic_values.push(packed_value)
                } else {
                    arguments.push(argument_value)
                }
            } else {
                assigned.set(target, argument_value)
            }
        }
        /* 补齐缺省实参：有默认值就求值默认表达式，没有就填 0 */
        var parameter_index = 0
        while parameter_index < parameter_nodes.length {
            if parameter_index == variadic_index {
                /* 可变参数位置：把手上的额外实参打包成 Vector */
                var packed_elements: Vector<int> = variadic_values
                var packed = this.newRegister()
                var packed_literal = MirInstr.make(MirOpcode.MoVectorLiteral)
                packed_literal.dest = packed
                packed_literal.arguments = packed_elements
                var variadic_type = this.context.nodeType(parameter_nodes[parameter_index].nodeId)
                packed_literal.intValue = this.element_tag(variadic_type)
                this.push(packed_literal)
                arguments.push(packed)
            } else if assigned.has(parameter_index) {
                arguments.push(assigned[parameter_index])
            } else if parameter_nodes[parameter_index].defaultValue != nil {
                var default_value = this.lowerExpression(parameter_nodes[parameter_index].defaultValue)
                if this.ownsResult(parameter_nodes[parameter_index].defaultValue) {
                    fresh_arguments.push(default_value)
                }
                arguments.push(default_value)
            } else {
                arguments.push(this.emitConstInt(0))
            }
            parameter_index += 1
        }
        return arguments
    }

    /* 直接函数调用：实参求值 + MoCall（extern 直接写外部名字）。 */
    emitFunctionCall(expression: CallExpr, callee_symbol: Symbol): int {
        var fresh_arguments: Vector<int> = []
        var callee_declaration = callee_symbol.declaration
        var callee_is_extern = callee_declaration != nil &&
                               callee_declaration is FunctionDeclNode &&
                               (callee_declaration as FunctionDeclNode).isExtern
        var arguments: Vector<int> = this.lowerCallArguments(expression.arguments, callee_symbol,
                                                             callee_is_extern, fresh_arguments)
        var call = MirInstr.make(MirOpcode.MoCall)
        call.dest = this.newRegister()
        /* 返回内联值（POD 结构体 / 定长数组）时，由调用方提供返回缓冲，
         * 缓冲地址是隐含的第 0 个实参；调用结果就是这块缓冲。 */
        var inline_buffer = -1
        if !callee_is_extern {
            inline_buffer = this.attachInlineReturnBuffer(arguments,
                                                         this.symbolReturnType(callee_symbol))
        }
        /* 多返回值：调用方再提供一块隐藏返回缓冲（紧跟在内联返回缓冲之后） */
        var multi_buffer = -1
        if !callee_is_extern && callee_symbol.type != nil && callee_symbol.type.isMultiReturn() {
            var slot_count = callee_symbol.type.allReturnTypes().length
            if slot_count < 1 {
                slot_count = 1
            }
            multi_buffer = this.newRegister()
            this.markWide(multi_buffer, slot_count * 8)
            var clear_multi = MirInstr.make(MirOpcode.MoZeroBytes)
            clear_multi.src1 = multi_buffer
            clear_multi.intValue = slot_count * 8
            this.push(clear_multi)
            arguments.push(multi_buffer)
        }
        call.arguments = arguments
        var intrinsic_symbol = this.hardwareIntrinsicSymbol(callee_symbol, arguments)
        if intrinsic_symbol.length > 0 {
            call.symbol = intrinsic_symbol
        } else if callee_is_extern {
            call.symbol = callee_symbol.name
        } else {
            call.symbol = mir_function_symbol_of(callee_symbol)
            this.requestedSymbols.push(callee_symbol)
        }
        this.push(call)
        for fresh_argument in fresh_arguments {
            this.emitReleaseRegister(fresh_argument)
        }
        this.emitExceptionCheck()
        if inline_buffer >= 0 {
            return inline_buffer
        }
        if multi_buffer >= 0 {
            if this.multiReturnWanted {
                this.multiReturnWanted = false
                return multi_buffer
            }
            /* 单值上下文里取第 1 个返回值 */
            var first_slot = this.newRegister()
            var first_load = MirInstr.make(MirOpcode.MoLoadField)
            first_load.dest = first_slot
            first_load.src1 = multi_buffer
            first_load.intValue = 0
            first_load.elementWidth = 8
            var first_type = this.symbolReturnType(callee_symbol)
            first_load.isFloatField = first_type != nil && first_type.isFloat()
            this.push(first_load)
            return first_slot
        }
        return call.dest
    }

    /* 接收者元素类型是否为类型参数（泛型体内的 Vector<K>）：那种情况下实参本身
     * 就是 16 字节箱的地址，必须走真正的泛型方法调用。 */
    vectorElementIsTypeParameter(receiver_type: TypeInfo): bool {
        if receiver_type == nil || receiver_type.typeArguments.length == 0 {
            return false
        }
        return receiver_type.typeArguments[0].isTypeParameter()
    }

    /* Vector/List/Array 的 get / set / insert / contains / indexOf：
     * 按"原始值 + 标签"调运行时助手。返回 -1 表示不是这几种方法，
     * 调用方继续走普通方法调用。 */
    lowerVectorValueMethod(expression: CallExpr, member: MemberExpr,
                           receiver_type: TypeInfo): int {
        var method_name = member.memberName
        var is_get = method_name == "get" && expression.arguments.length >= 1
        var is_set = method_name == "set" && expression.arguments.length >= 2
        var is_insert = method_name == "insert" && expression.arguments.length >= 2
        var is_contains = method_name == "contains" && expression.arguments.length >= 1
        var is_index_of = method_name == "indexOf" && expression.arguments.length >= 1
        if !is_get && !is_set && !is_insert && !is_contains && !is_index_of {
            return -1
        }
        var vector_value = this.lowerExpression(member.receiver)
        /* 取元素：类方法的 get 返回的是"借用箱地址"（泛型约定），调用点的
         * 静态类型却是元素类型，直接调用会把箱地址当元素值用（打印/算术全错）。
         * 与下标 v[i] 一样改走 rt_vec_get，直接取载荷。 */
        if is_get {
            var get_arguments: Vector<int> = []
            get_arguments.push(vector_value)
            get_arguments.push(this.lowerExpression(expression.arguments[0].value))
            return this.emitRuntimeHelper("rt_vec_get", get_arguments)
        }
        if is_set || is_insert {
            var index_value = this.lowerExpression(expression.arguments[0].value)
            var value_argument = expression.arguments[1].value
            var value_register = this.lowerExpression(value_argument)
            var store_arguments: Vector<int> = []
            store_arguments.push(vector_value)
            store_arguments.push(index_value)
            store_arguments.push(value_register)
            this.appendTagArgument(store_arguments,
                                   this.element_tag(this.context.nodeType(value_argument.nodeId)))
            if is_set {
                this.emitRuntimeHelper("rt_vec_set", store_arguments)
            } else {
                this.emitRuntimeHelper("rt_vec_insert", store_arguments)
            }
            if this.ownsResult(value_argument) {
                this.emitReleaseRegister(value_register)
            }
            return vector_value
        }
        var needle_argument = expression.arguments[0].value
        var needle_value = this.lowerExpression(needle_argument)
        var lookup_arguments: Vector<int> = []
        lookup_arguments.push(vector_value)
        lookup_arguments.push(needle_value)
        this.appendTagArgument(lookup_arguments,
                               this.element_tag(this.context.nodeType(needle_argument.nodeId)))
        if is_contains {
            return this.emitRuntimeHelper("rt_vec_contains", lookup_arguments)
        }
        return this.emitRuntimeHelper("rt_vec_index_of", lookup_arguments)
    }

    /* Set.add / has / remove：按"原始值 + 标签"调运行时助手；-1 表示不处理 */
    lowerSetValueMethod(expression: CallExpr, member: MemberExpr): int {
        var method_name = member.memberName
        if expression.arguments.length < 1 {
            return -1
        }
        var helper = ""
        if method_name == "push" {
            helper = "rt_set_add"
        } else if method_name == "has" {
            helper = "rt_set_has"
        } else if method_name == "remove" {
            helper = "rt_set_remove"
        } else {
            return -1
        }
        var set_value = this.lowerExpression(member.receiver)
        var key_argument = expression.arguments[0].value
        var key_value = this.lowerExpression(key_argument)
        var set_arguments: Vector<int> = []
        set_arguments.push(set_value)
        set_arguments.push(key_value)
        this.appendTagArgument(set_arguments,
                               this.element_tag(this.context.nodeType(key_argument.nodeId)))
        var result = this.emitRuntimeHelper(helper, set_arguments)
        if this.ownsResult(key_argument) {
            this.emitReleaseRegister(key_value)
        }
        return result
    }

    /* 接口方法派发：把"实现该接口的类"逐个展开成类型判定 + 直接调用。
     * 类 id 存在对象头 [0]，判定用 MoIsInstance；命中即调用该类的实现。 */
    lowerInterfaceCall(expression: CallExpr, member: MemberExpr,
                       interface_info: ClassInfo, method_name: string): int {
        var receiver = this.lowerExpression(member.receiver)
        var arguments: Vector<int> = []
        var fresh_arguments: Vector<int> = []
        arguments.push(receiver)
        var interface_symbol = this.context.nodeSymbol(member.nodeId)
        if interface_symbol != nil {
            var interface_arguments: Vector<int> = this.lowerCallArguments(expression.arguments,
                                                                            interface_symbol,
                                                                            false,
                                                                            fresh_arguments)
            for interface_argument in interface_arguments {
                arguments.push(interface_argument)
            }
        } else {
            for argument in expression.arguments {
                var argument_value = this.lowerExpression(argument.value)
                if this.ownsResult(argument.value) {
                    fresh_arguments.push(argument_value)
                }
                arguments.push(argument_value)
            }
        }
        var dest = this.newRegister()
        /* 接口方法按值返回内联值时，返回缓冲由调用方提供并追加在实参末尾 */
        var interface_buffer = this.attachInlineReturnBuffer(arguments,
                                 this.symbolReturnType(this.context.nodeSymbol(member.nodeId)))
        var end_label = this.newLabel("iface_end")
        for candidate in this.context.allClasses {
            if candidate.isInterface() || candidate.isEnum() {
                continue
            }
            if !candidate.satisfiesInterface(interface_info) {
                continue
            }
            var implementations = candidate.findMethods(method_name)
            if implementations.length == 0 {
                continue
            }
            var condition = this.newRegister()
            var probe = MirInstr.make(MirOpcode.MoIsInstance)
            probe.dest = condition
            probe.src1 = receiver
            probe.intValue = fnv1a_text(candidate.qualifiedName)
            this.push(probe)
            var skip_label = this.newLabel("iface_skip")
            var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
            branch.src1 = condition
            branch.target = skip_label
            this.push(branch)
            var call = MirInstr.make(MirOpcode.MoCallMethod)
            call.dest = dest
            call.arguments = arguments
            call.symbol = mir_method_symbol(candidate.packageName, candidate.name, method_name)
            this.push(call)
            this.releaseFreshRegisters(fresh_arguments)
            this.emitExceptionCheck()
            this.requestedSymbols.push(implementations[0].symbol)
            var jump_end = MirInstr.make(MirOpcode.MoJump)
            jump_end.target = end_label
            this.push(jump_end)
            this.emitLabel(skip_label)
        }
        /* 没有任何实现命中：返回 0（等价于"接口方法未实现"） */
        this.releaseFreshRegisters(fresh_arguments)
        var zero = this.emitConstInt(0)
        var fallback = MirInstr.make(MirOpcode.MoMove)
        fallback.dest = dest
        fallback.src1 = zero
        this.push(fallback)
        this.emitLabel(end_label)
        if interface_buffer >= 0 {
            return interface_buffer
        }
        return dest
    }

    /* super.method(args)：调用父类实现，this 作为隐含第 0 个实参。 */
    lowerSuperMethodCall(expression: CallExpr, member: MemberExpr): int {
        var base: ClassInfo = nil
        if this.ownerClass != nil {
            base = this.ownerClass.baseClass
        }
        if base == nil {
            this.backendError(expression, "super.方法 找不到父类")
            return this.emitConstInt(0)
        }
        var base_methods = base.findMethods(member.memberName)
        if base_methods.length == 0 {
            this.backendError(expression, "父类没有方法 '" + member.memberName + "'")
            return this.emitConstInt(0)
        }
        var arguments: Vector<int> = []
        var fresh_arguments: Vector<int> = []
        arguments.push(this.thisRegister)
        var super_method_symbol = this.context.nodeSymbol(member.nodeId)
        if super_method_symbol == nil {
            super_method_symbol = base_methods[0].symbol
        }
        var super_arguments: Vector<int> = this.lowerCallArguments(expression.arguments,
                                                                    super_method_symbol, false,
                                                                    fresh_arguments)
        for super_argument in super_arguments {
            arguments.push(super_argument)
        }
        var call = MirInstr.make(MirOpcode.MoCallMethod)
        call.dest = this.newRegister()
        /* 按值返回内联值时同样要提供返回缓冲 */
        var super_buffer = this.attachInlineReturnBuffer(arguments,
                                                         this.symbolReturnType(base_methods[0].symbol))
        call.arguments = arguments
        call.symbol = mir_method_symbol(base.packageName, base.name, member.memberName)
        this.push(call)
        this.releaseFreshRegisters(fresh_arguments)
        this.emitExceptionCheck()
        this.requestedSymbols.push(base_methods[0].symbol)
        if super_buffer >= 0 {
            return super_buffer
        }
        return call.dest
    }

    /* 实例方法调用：receiver 作为隐式第 0 个实参。 */
    /* Object.typeName()/toString() 的默认实现：按类 id 派发。
     * 命中类的自己实现就调用它，否则返回类名常量（与 Object 的默认语义一致）。 */
    lowerObjectReflectionCall(member: MemberExpr, method_name: string): int {
        return this.lowerObjectReflection(this.lowerExpression(member.receiver), method_name)
    }

    lowerObjectReflection(receiver: int, method_name: string): int {
        var dest = this.newRegister()
        var end_label = this.newLabel("reflect_end")
        for candidate in this.context.allClasses {
            if candidate.isInterface() || candidate.isEnum() {
                continue
            }
            var condition = this.newRegister()
            var probe = MirInstr.make(MirOpcode.MoIsInstance)
            probe.dest = condition
            probe.src1 = receiver
            probe.intValue = fnv1a_text(candidate.qualifiedName)
            this.push(probe)
            var skip_label = this.newLabel("reflect_skip")
            var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
            branch.src1 = condition
            branch.target = skip_label
            this.push(branch)
            var own_method: MethodInfo = nil
            var methods = candidate.findMethods(method_name)
            var index = 0
            while index < methods.length {
                if methods[index].ownerClass == candidate {
                    own_method = methods[index]
                }
                index += 1
            }
            if own_method != nil {
                var call_arguments: Vector<int> = []
                call_arguments.push(receiver)
                var call = MirInstr.make(MirOpcode.MoCallMethod)
                call.dest = dest
                call.arguments = call_arguments
                call.symbol = mir_method_symbol(candidate.packageName, candidate.name, method_name)
                this.push(call)
                this.requestedSymbols.push(own_method.symbol)
            } else {
                var class_name_value = this.emitConstString(candidate.name)
                var move = MirInstr.make(MirOpcode.MoMove)
                move.dest = dest
                move.src1 = class_name_value
                this.push(move)
            }
            var jump_end = MirInstr.make(MirOpcode.MoJump)
            jump_end.target = end_label
            this.push(jump_end)
            this.emitLabel(skip_label)
        }
        /* 兜底：内建容器（String/Vector/Map/Set…）没有类 id，按 kind 取类型名 */
        var kind_arguments: Vector<int> = []
        kind_arguments.push(receiver)
        var kind_value = this.emitRuntimeHelper("rt_kind_of", kind_arguments)
        var name_arguments: Vector<int> = []
        name_arguments.push(kind_value)
        var fallback = MirInstr.make(MirOpcode.MoMove)
        fallback.dest = dest
        fallback.src1 = this.emitRuntimeHelper("rt_kind_name", name_arguments)
        this.push(fallback)
        this.emitLabel(end_label)
        return dest
    }

    lowerMethodCall(expression: CallExpr, member: MemberExpr): int {
        /* super.method(args)：显式调用父类实现 */
        if member.receiver is SuperExpr {
            return this.lowerSuperMethodCall(expression, member)
        }
        /* Object 的 typeName()/toString()：y2 的对象头 [0] 是类 id（哈希）而不是
         * 类型描述符指针，运行时的 rt_type_name 会把它当指针解引用直接崩。
         * 这里按类 id 逐个判定，命中后返回类名常量（类自己实现了该方法的就调它）。 */
        if (member.memberName == "typeName" || member.memberName == "toString") &&
           expression.arguments.length == 0 {
            var object_symbol = this.context.nodeSymbol(member.nodeId)
            var is_object_method = object_symbol != nil &&
                                   object_symbol.kind == SymbolKind.SkMethod &&
                                   object_symbol.ownerClass != nil &&
                                   object_symbol.ownerClass.name == "Object"
            var dynamic_receiver_type = this.context.nodeType(member.receiver.nodeId)
            var is_dynamic_receiver = dynamic_receiver_type == nil ||
                                      dynamic_receiver_type.isAny() ||
                                      dynamic_receiver_type.isTypeParameter()
            if is_object_method || is_dynamic_receiver {
                return this.lowerObjectReflectionCall(member, member.memberName)
            }
        }
        /* 模块限定函数调用（os.args() / os.exit(1)）：语义层已经把成员节点
         * 绑定到包级函数符号，这里按普通函数调用处理。 */
        var qualifier_symbol = this.context.nodeSymbol(member.nodeId)
        if qualifier_symbol != nil && qualifier_symbol.kind == SymbolKind.SkFunction {
            return this.emitFunctionCall(expression, qualifier_symbol)
        }
        /* 静态方法调用（File.open(path) / SourceFile.load(p)）：接收者只是类型名，
         * 不是实参，直接按"类限定函数"发射。 */
        if this.context.nodeStaticClass(member.receiver.nodeId) != nil {
            var static_symbol = this.context.nodeSymbol(member.nodeId)
            if static_symbol == nil || static_symbol.ownerClass == nil {
                this.backendError(expression, "MIR 无法解析静态方法 '" + member.memberName + "'")
                return this.emitConstInt(0)
            }
            var static_arguments: Vector<int> = []
            var static_fresh: Vector<int> = []
            static_arguments = this.lowerCallArguments(expression.arguments, static_symbol, false,
                                                       static_fresh)
            var static_call = MirInstr.make(MirOpcode.MoCallMethod)
            static_call.dest = this.newRegister()
            /* 静态方法没有 this：返回缓冲是第 0 个实参 */
            var static_buffer = this.attachInlineReturnBuffer(static_arguments,
                                                              this.symbolReturnType(static_symbol))
            static_call.arguments = static_arguments
            static_call.symbol = mir_method_symbol(static_symbol.ownerClass.packageName,
                                                   static_symbol.ownerClass.name,
                                                   static_symbol.name)
            this.push(static_call)
            this.releaseFreshRegisters(static_fresh)
            this.requestedSymbols.push(static_symbol)
            if static_buffer >= 0 {
                return static_buffer
            }
            return static_call.dest
        }
        /* 接口类型接收者：按"实现了该接口的类"逐个做类型判定，命中的分支直接
         * 调该类的实现（y2 的对象头 [0] 是类 id，不需要虚表）。 */
        if qualifier_symbol != nil && qualifier_symbol.ownerClass != nil &&
           qualifier_symbol.ownerClass.kind == ClassKind.CkInterface {
            return this.lowerInterfaceCall(expression, member,
                                           qualifier_symbol.ownerClass,
                                           member.memberName)
        }
        /* Vector.push(x)：内联扩容 + 追加，不经过虚派发 */
        var receiver_type = this.context.nodeType(member.receiver.nodeId)
        var receiver_is_vector = false
        if receiver_type != nil && receiver_type.isClassType() && receiver_type.classInfo != nil {
            /* 只能按类名判定：Map<string, Vector<byte[]>> 的类型名里也含 "Vector"。
             * List 与 Vector 布局/元素约定完全一致（元素 16 字节装箱），
             * 一起走"原始值 + 标签"的运行时助手，否则调用点传原始值、
             * 类方法按箱地址解引用，会直接踩野指针。 */
            var receiver_class_name = receiver_type.classInfo.name
            if receiver_class_name == "Vector" || receiver_class_name == "List" {
                receiver_is_vector = true
            }
        }
        /* 动态原生数组（int[] / byte[]）的对象头布局与 Vector 一致，
         * contains/indexOf 同样按"原始值 + 标签"走运行时助手（类方法里那些
         * 接口按"装箱值地址"解引用，调用点手上是原始值，直接调会崩）。 */
        var receiver_is_native_array = receiver_type != nil &&
                                       receiver_type.isNativeArray() &&
                                       !this.isInlineArrayType(receiver_type)
        if member.memberName == "push" && receiver_is_vector {
            /* 元素类型是类型参数（泛型体内的 Vector<K>）时，实参在运行期是原始值，
             * 编译期不知道标签：交给运行时按值判标签（rt_vec_add_value）。 */
            var elem_is_tparam = false
            if receiver_type != nil && receiver_type.typeArguments.length > 0 {
                elem_is_tparam = receiver_type.typeArguments[0].isTypeParameter()
            }
            var vector_value = this.lowerExpression(member.receiver)
            var add_arguments: Vector<int> = []
            add_arguments.push(vector_value)
            var add_fresh = -1
            if expression.arguments.length > 0 {
                add_fresh = this.lowerExpression(expression.arguments[0].value)
                add_arguments.push(add_fresh)
            } else {
                add_arguments.push(this.emitConstInt(0))
            }
            if elem_is_tparam {
                this.emitRuntimeHelper("rt_vec_add_value", add_arguments)
            } else {
                this.appendTagArgument(add_arguments,
                    this.element_tag(this.context.nodeType(expression.arguments[0].value.nodeId)))
                this.emitRuntimeHelper("rt_vec_add", add_arguments)
            }
            /* 运行时容器已经把元素 retain 进缓冲，新建实参的临时计数还回去 */
            if expression.arguments.length > 0 && this.ownsResult(expression.arguments[0].value) {
                this.emitReleaseRegister(add_fresh)
            }
            return vector_value
        }
        /* Vector 的 set/insert/contains/indexOf：与 add 同理走按值助手
         * （泛型形参 T 的装箱约定只在运行时内部成立，调用点手上是原始值）。 */
        if receiver_is_vector && !this.vectorElementIsTypeParameter(receiver_type) {
            var vector_helper = this.lowerVectorValueMethod(expression, member, receiver_type)
            if vector_helper >= 0 {
                return vector_helper
            }
        }
        if receiver_is_native_array {
            var array_helper = this.lowerVectorValueMethod(expression, member, receiver_type)
            if array_helper >= 0 {
                return array_helper
            }
        }
        /* Set 的 add/has/remove：同 Map，按"原始值 + 标签"调运行时助手 */
        if this.isSetType(receiver_type) {
            var set_helper = this.lowerSetValueMethod(expression, member)
            if set_helper >= 0 {
                return set_helper
            }
        }
        /* Map.set / Map.get / Map.has：内联哈希表探测 */
        if this.isMapType(receiver_type) {
            var map_result = this.lowerMapCall(expression, member)
            if map_result >= 0 {
                return map_result
            }
        }
        /* String 方法：内联成后端专用指令（不调用 runtime.String 的方法体）。
         * 类型未知（any / 未解析的接口字段）时也按方法名兜底：鸭子类型语言里
         * `x.endsWith(...)` 的语义与 x 的静态类型无关，运行期就是字符串。 */
        if this.isStringLikeType(receiver_type) || receiver_type == nil ||
           receiver_type.isAny() {
            var string_result = this.lowerStringCall(expression, member)
            if string_result >= 0 {
                return string_result
            }
        }
        var method_symbol = this.context.nodeSymbol(member.nodeId)
        if method_symbol == nil || method_symbol.ownerClass == nil {
            /* 类型参数/未知类型（例如泛型容器的元素 T、Object/any 形参）上的
             * 方法调用：按"实现了该方法名的类"逐个做运行期类 id 判定后调用。
             * 全都不是（例如把 any 当字符串用）时退回字符串内联指令。 */
            var dynamic_result = this.lowerDynamicMethodCall(expression, member)
            if dynamic_result >= 0 {
                return dynamic_result
            }
            var name_fallback = this.lowerStringCall(expression, member)
            if name_fallback >= 0 {
                return name_fallback
            }
            this.backendError(expression, "MIR 无法解析方法调用 '" + member.memberName + "'")
            return this.emitConstInt(0)
        }
        var receiver = this.lowerMethodReceiver(member)
        var arguments: Vector<int> = []
        var fresh_arguments: Vector<int> = []
        arguments.push(receiver)
        /* 方法实参与函数共用同一套准备逻辑：缺省参数补齐、可变参数打包 */
        var method_arguments: Vector<int> = this.lowerCallArguments(expression.arguments, method_symbol,
                                                                    false, fresh_arguments)
        for method_argument in method_arguments {
            arguments.push(method_argument)
        }
        /* 动态派发：接收者静态类（含自身）的子树里只要有人实现同名方法，
         * 就按对象头的类 id 逐个判定后调用对应实现；否则直接静态调用。 */
        var dispatch_candidates: Vector<ClassInfo> = []
        for candidate in this.context.allClasses {
            if candidate.isInterface() || candidate.isEnum() {
                continue
            }
            if !candidate.isSubclassOf(method_symbol.ownerClass) {
                continue
            }
            if candidate.findMethods(member.memberName).length == 0 {
                continue
            }
            dispatch_candidates.push(candidate)
        }
        /* 返回内联值时先分配返回缓冲：所有派发分支共用同一个缓冲 */
        var inline_method_buffer = this.attachInlineReturnBuffer(arguments,
                                                                 this.symbolReturnType(method_symbol))
        if dispatch_candidates.length <= 1 {
            var call = MirInstr.make(MirOpcode.MoCallMethod)
            call.dest = this.newRegister()
            call.arguments = arguments
            call.symbol = mir_method_symbol(method_symbol.ownerClass.packageName,
                                            method_symbol.ownerClass.name, method_symbol.name)
            this.push(call)
            this.releaseFreshRegisters(fresh_arguments)
            this.emitExceptionCheck()
            this.requestedSymbols.push(method_symbol)
            if inline_method_buffer >= 0 {
                return inline_method_buffer
            }
            return call.dest
        }
        var dest = this.newRegister()
        var end_label = this.newLabel("dispatch_end")
        for candidate in dispatch_candidates {
            var condition = this.newRegister()
            var probe = MirInstr.make(MirOpcode.MoIsInstance)
            probe.dest = condition
            probe.src1 = receiver
            probe.intValue = fnv1a_text(candidate.qualifiedName)
            this.push(probe)
            var skip_label = this.newLabel("dispatch_skip")
            var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
            branch.src1 = condition
            branch.target = skip_label
            this.push(branch)
            var call = MirInstr.make(MirOpcode.MoCallMethod)
            call.dest = dest
            call.arguments = arguments
            /* 符号必须按"方法真正的声明类"取：候选类可能只是继承了这个方法，
             * 用候选类名会得到一个从未生成的符号（链接期未定义）。 */
            var candidate_methods = candidate.findMethods(member.memberName)
            var declaring_class = candidate
            if candidate_methods.length > 0 && candidate_methods[0].symbol != nil &&
               candidate_methods[0].symbol.ownerClass != nil {
                declaring_class = candidate_methods[0].symbol.ownerClass
            }
            call.symbol = mir_method_symbol(declaring_class.packageName, declaring_class.name,
                                            member.memberName)
            this.push(call)
            if candidate_methods.length > 0 {
                this.requestedSymbols.push(candidate_methods[0].symbol)
            }
            var jump_end = MirInstr.make(MirOpcode.MoJump)
            jump_end.target = end_label
            this.push(jump_end)
            this.emitLabel(skip_label)
        }
        /* 兜底：没有命中任何实现时按静态类型调用一次 */
        var fallback = MirInstr.make(MirOpcode.MoCallMethod)
        fallback.dest = dest
        fallback.arguments = arguments
        fallback.symbol = mir_method_symbol(method_symbol.ownerClass.packageName,
                                            method_symbol.ownerClass.name, method_symbol.name)
        this.push(fallback)
        this.requestedSymbols.push(method_symbol)
        this.emitLabel(end_label)
        this.releaseFreshRegisters(fresh_arguments)
        if inline_method_buffer >= 0 {
            return inline_method_buffer
        }
        return dest
    }

    /* 接收者静态类型未知（any / 泛型参数）时的方法调用：
     * 按方法名在全部具体类里找实现，逐个做类 id 判定后调用；-1 表示一个都没有。 */
    lowerDynamicMethodCall(expression: CallExpr, member: MemberExpr): int {
        var candidates: Vector<ClassInfo> = []
        for candidate in this.context.allClasses {
            if candidate.isInterface() || candidate.isEnum() {
                continue
            }
            if candidate.findMethods(member.memberName).length == 0 {
                continue
            }
            candidates.push(candidate)
        }
        if candidates.length == 0 {
            return -1
        }
        var receiver = this.lowerMethodReceiver(member)
        var arguments: Vector<int> = []
        var fresh_arguments: Vector<int> = []
        arguments.push(receiver)
        for argument in expression.arguments {
            var argument_value = this.lowerExpression(argument.value)
            if this.ownsResult(argument.value) {
                fresh_arguments.push(argument_value)
            }
            arguments.push(argument_value)
        }
        var dest = this.newRegister()
        /* 动态派发：返回类型按"第一个实现"取（所有候选必须同签名） */
        var dynamic_return_type: TypeInfo = nil
        var dynamic_methods = candidates[0].findMethods(member.memberName)
        if dynamic_methods.length > 0 {
            dynamic_return_type = this.symbolReturnType(dynamic_methods[0].symbol)
        }
        var dynamic_buffer = this.attachInlineReturnBuffer(arguments, dynamic_return_type)
        var end_label = this.newLabel("dynamic_end")
        for candidate in candidates {
            var methods = candidate.findMethods(member.memberName)
            if methods.length == 0 {
                continue
            }
            var condition = this.newRegister()
            var probe = MirInstr.make(MirOpcode.MoIsInstance)
            probe.dest = condition
            probe.src1 = receiver
            probe.intValue = fnv1a_text(candidate.qualifiedName)
            this.push(probe)
            var skip_label = this.newLabel("dynamic_skip")
            var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
            branch.src1 = condition
            branch.target = skip_label
            this.push(branch)
            var declaring_class = candidate
            if methods[0].symbol != nil && methods[0].symbol.ownerClass != nil {
                declaring_class = methods[0].symbol.ownerClass
            }
            var call = MirInstr.make(MirOpcode.MoCallMethod)
            call.dest = dest
            call.arguments = arguments
            call.symbol = mir_method_symbol(declaring_class.packageName, declaring_class.name,
                                            member.memberName)
            this.push(call)
            this.requestedSymbols.push(methods[0].symbol)
            var jump_end = MirInstr.make(MirOpcode.MoJump)
            jump_end.target = end_label
            this.push(jump_end)
            this.emitLabel(skip_label)
        }
        var zero = this.emitConstInt(0)
        var fallback = MirInstr.make(MirOpcode.MoMove)
        fallback.dest = dest
        fallback.src1 = zero
        this.push(fallback)
        this.emitLabel(end_label)
        this.releaseFreshRegisters(fresh_arguments)
        if dynamic_buffer >= 0 {
            return dynamic_buffer
        }
        return dest
    }

    /* 归还"新建实参"的临时计数（调用结束后做，被调方只借用实参） */
    releaseFreshRegisters(fresh: Vector<int>) {
        for register in fresh {
            this.emitReleaseRegister(register)
        }
    }

    /* {k: v, ...} 映射字面量：建空表后逐项 set（复用运行时的哈希表规则） */
    lowerMapLiteral(expression: MapLiteralExpr): int {
        this.usesMap = true
        var empty_arguments: Vector<int> = []
        var map_value = this.emitRuntimeHelper("rt_map_new", empty_arguments)
        for entry in expression.entries {
            this.emitMapSetCall(map_value, entry.key, entry.value)
        }
        return map_value
    }

    /* {k: v} 之外的空字面量也走这里：new Map<K,V>() 与 {} 等价 */

    /* 定长数组字面量 → 内联缓冲（元素按自然宽度紧凑写入）。
     * 返回的是这块缓冲的地址，与 T[N] 变量的表示一致。 */
    lowerInlineArrayLiteral(expression: ArrayLiteralExpr, array_type: TypeInfo): int {
        var bytes = this.inlineArrayBytes(array_type)
        var buffer = this.newRegister()
        this.markWide(buffer, bytes)
        var clear = MirInstr.make(MirOpcode.MoZeroBytes)
        clear.src1 = buffer
        clear.intValue = bytes
        this.push(clear)
        var element_index = 0
        for element in expression.elements {
            var element_value = this.lowerExpression(element)
            this.lowerPointerIndex(0, buffer, this.emitConstInt(element_index),
                                   array_type.elementType, true, element_value)
            element_index += 1
        }
        return buffer
    }

    /* 数组字面量 → Vector 对象 */
    lowerArrayLiteral(expression: ArrayLiteralExpr): int {
        /* 目标类型是动态原生数组（int[] / byte[]）时，要按原生数组布局
         * （对象头 + 紧凑数据）建对象，否则 Array 的方法会按错误布局读。 */
        var literal_type = this.context.nodeType(expression.nodeId)
        if literal_type != nil && literal_type.isNativeArray() &&
           !this.isInlineArrayType(literal_type) {
            var native_dest = this.newRegister()
            var create = MirInstr.make(MirOpcode.MoNewArray)
            create.dest = native_dest
            create.src1 = this.emitConstInt(expression.elements.length)
            create.intValue = native_element_size(literal_type.elementType)
            create.src2 = this.emitConstInt(this.element_tag(literal_type.elementType))
            this.push(create)
            var native_index = 0
            for element in expression.elements {
                var native_value = this.lowerExpression(element)
                var native_store = MirInstr.make(MirOpcode.MoArrayStore)
                native_store.src1 = native_dest
                native_store.src2 = this.emitConstInt(native_index)
                var native_arguments: Vector<int> = []
                native_arguments.push(native_value)
                native_store.arguments = native_arguments
                native_store.intValue = native_element_size(literal_type.elementType)
                this.push(native_store)
                var native_element_type = this.context.nodeType(element.nodeId)
                if this.isArcType(native_element_type) && !this.ownsResult(element) {
                    this.emitRetainRegister(native_value)
                }
                native_index += 1
            }
            return native_dest
        }
        var elements: Vector<int> = []
        for element in expression.elements {
            var element_value = this.lowerExpression(element)
            /* 运行时销毁容器时会释放带 Ref 标签的元素，所以容器必须自己持有一份
             * 计数：借用来的元素在此 retain；新建元素直接接管它的临时计数。 */
            var element_type = this.context.nodeType(element.nodeId)
            if this.isArcType(element_type) && !this.ownsResult(element) {
                this.emitRetainRegister(element_value)
            }
            elements.push(element_value)
        }
        var dest = this.newRegister()
        var literal = MirInstr.make(MirOpcode.MoVectorLiteral)
        literal.dest = dest
        literal.arguments = elements
        var element_type: TypeInfo = nil
        if literal_type != nil && literal_type.typeArguments.length > 0 {
            element_type = literal_type.typeArguments[0]
        }
        literal.intValue = this.element_tag(element_type)
        this.push(literal)
        return dest
    }

    /* 下标读：v[i]。原生数组按元素宽度紧凑读取，Vector/Map 走装箱元素。 */
    lowerIndexRead(expression: IndexExpr): int {
        var target_value = this.lowerExpression(expression.receiver)
        var index_value = this.lowerExpression(expression.index)
        var dest = this.newRegister()
        var receiver_type = this.context.nodeType(expression.receiver.nodeId)
        /* 定长数组 T[N]：值是首元素地址，按 i*sizeof(T) 直接读写（无对象头） */
        if this.isInlineArrayType(receiver_type) {
            return this.lowerPointerIndex(dest, target_value, index_value,
                                          receiver_type.elementType, false, -1)
        }
        if receiver_type != nil && receiver_type.isNativeArray() {
            var load_array = MirInstr.make(MirOpcode.MoArrayLoad)
            load_array.dest = dest
            load_array.src1 = target_value
            load_array.src2 = index_value
            load_array.intValue = native_element_size(receiver_type.elementType)
            this.push(load_array)
            return dest
        }
        /* p[i]（Ptr<T>）：地址 = base + i*sizeof(T)，按元素宽度读 */
        if receiver_type != nil && receiver_type.isPointer() && receiver_type.elementType != nil {
            return this.lowerPointerIndex(dest, target_value, index_value, receiver_type.elementType,
                                          false, -1)
        }
        var read_arguments: Vector<int> = []
        read_arguments.push(target_value)
        read_arguments.push(index_value)
        /* Map 的 m[k] 等价于 m.get(k)：键要先按哈希探测，交给运行时做；
         * Vector 的 v[i] 也要按对象里的 esz 换算（可能是紧凑存放）。 */
        if this.isMapType(receiver_type) {
            this.appendTagArgument(read_arguments,
                                   this.element_tag(this.context.nodeType(expression.index.nodeId)))
            return this.emitRuntimeHelper("rt_map_get", read_arguments)
        }
        return this.emitRuntimeHelper("rt_vec_get", read_arguments)
    }

    /* 元素装箱标签：整数 2、浮点 3、引用类型 5 */
    /* 元素装箱标签：与 runtime 的 Tag 枚举严格一致（Nil=0 Bool=1 Int=2
     * Uint=3 Float=4 Ref=5）。以前浮点这里写 3，会和 Uint 撞值，
     * 运行时按标签还原装箱值时会读错类型。 */
    element_tag(element_type: TypeInfo): int {
        if element_type != nil {
            if element_type.isFloat() {
                return 4
            }
            if element_type.name == "bool" {
                return 1
            }
            if element_type.isInteger() {
                return 2
            }
        }
        return 5
    }

    /* 取地址：局部量取栈槽地址（并强制它留在栈槽），全局量取 .data 地址。 */
    lowerAddressOf(expression: AddressOfExpr): int {
        var operand = expression.operand
        var dest = this.newRegister()
        if operand is IdentifierExpr {
            var symbol = this.context.nodeSymbol(operand.nodeId)
            if symbol != nil && symbol.kind == SymbolKind.SkGlobal {
                var global_address = MirInstr.make(MirOpcode.MoAddressOfGlobal)
                global_address.dest = dest
                global_address.symbol = symbol.qualifiedName
                this.push(global_address)
                return dest
            }
            if symbol != nil && symbol.mirRegister >= 0 {
                /* 定长数组 / POD 结构体：该 vreg 的值就是内联缓冲的首地址
                 * （&a == &a[0]，&s == &s 的第一字节） */
                if this.isInlineValueType(this.context.nodeType(operand.nodeId)) {
                    return symbol.mirRegister
                }
                var local_address = MirInstr.make(MirOpcode.MoAddressOf)
                local_address.dest = dest
                local_address.src1 = symbol.mirRegister
                this.push(local_address)
                this.forcedSpills.push(symbol.mirRegister)
                return dest
            }
        }
        this.backendError(expression, "MIR 暂不支持对该表达式取地址")
        return dest
    }

    /* 解引用读：dest = *ptr */
    lowerDereference(expression: DereferenceExpr): int {
        var pointer = this.lowerExpression(expression.operand)
        var dest = this.newRegister()
        /* 指向字节的指针按 1 字节读取（零扩展），否则读 8 字节 */
        var pointer_type = this.context.nodeType(expression.operand.nodeId)
        var load = MirInstr.make(MirOpcode.MoLoadIndirect)
        if this.pointsToByte(pointer_type) {
            load = MirInstr.make(MirOpcode.MoLoadIndirectByte)
        }
        load.dest = dest
        load.src1 = pointer
        this.push(load)
        return dest
    }

    /* 指针是否指向单字节整数（byte/int8/uint8/bool）。 */
    pointsToByte(pointer_type: TypeInfo): bool {
        if pointer_type == nil || !pointer_type.isPointer() || pointer_type.elementType == nil {
            return false
        }
        var element_name = pointer_type.elementType.name
        return element_name == "byte" || element_name == "uint8" ||
               element_name == "int8" || element_name == "bool"
    }

    /* 类型转换：整数↔浮点走 MoConvert，其余按位直通。 */
    lowerCast(expression: CastExpr): int {
        var operand = this.lowerExpression(expression.operand)
        var target_type = this.context.nodeType(expression.nodeId)
        var operand_type = this.context.nodeType(expression.operand.nodeId)
        if target_type != nil && operand_type != nil {
            /* (string)x：x 的静态类型是泛型形参 T 或 any 时，运行期可能是对象
             * 也可能是原始数值，按运行时值分派（堆里的对象取文本，其余当整数）。 */
            if target_type.isStringType() &&
               (operand_type.isBoxedValue || operand_type.isAny()) {
                var unknown_text: Vector<int> = []
                unknown_text.push(operand)
                return this.emitRuntimeHelper("rt_value_text", unknown_text)
            }
            if target_type.isFloat() && operand_type.isInteger() {
                var to_float_dest = this.newRegister()
                var to_float = MirInstr.make(MirOpcode.MoConvert)
                to_float.dest = to_float_dest
                to_float.src1 = operand
                to_float.intValue = 0
                this.push(to_float)
                this.forcedSpills.push(to_float_dest)
                return to_float_dest
            }
            if target_type.isInteger() && operand_type.isFloat() {
                var to_int_dest = this.newRegister()
                var to_int = MirInstr.make(MirOpcode.MoConvert)
                to_int.dest = to_int_dest
                to_int.src1 = operand
                to_int.intValue = 1
                this.push(to_int)
                return to_int_dest
            }
            if target_type.isStringType() && operand_type.isFloat() {
                /* (string)f：把 float64 的位模式交给运行时格式化（避免依赖浮点
                 * 实参传递约定：运行时按位重新解释成 float64 再格式化）。 */
                var float_bits: Vector<int> = []
                float_bits.push(operand)
                return this.emitRuntimeHelper("rt_float_text", float_bits)
            }
            if target_type.isStringType() && operand_type.name == "bool" {
                /* (string)true → "true"/"false"（与 v1 的布尔文本一致） */
                return this.emitBoolText(operand)
            }
            if target_type.isStringType() &&
               (operand_type.isInteger() || operand_type.isBool()) {
                /* (string)n：整数转 String 对象 */
                var to_string_dest = this.newRegister()
                var to_string = MirInstr.make(MirOpcode.MoConvert)
                to_string.dest = to_string_dest
                to_string.src1 = operand
                to_string.intValue = 2
                this.push(to_string)
                return to_string_dest
            }
        }
        return operand
    }

    /* 内建 print / println：与 v1 语义一致 —— 实参逐个转成 String，打包成
     * Vector<string>（16 字节整箱），交给运行时 println（空格分隔 + 换行）。 */
    lowerBuiltinPrint(expression: CallExpr, builtin_name: string): int {
        var elements: Vector<int> = []
        for argument in expression.arguments {
            elements.push(this.emitTextValue(argument.value))
        }
        var literal = MirInstr.make(MirOpcode.MoVectorLiteral)
        literal.dest = this.newRegister()
        literal.arguments = elements
        literal.intValue = 5
        this.push(literal)
        var call_arguments: Vector<int> = []
        call_arguments.push(literal.dest)
        var printed = this.emitRuntimeHelper("println", call_arguments)
        /* 这个容器只为本次打印临时构造：调用返回后销毁（元素随之释放） */
        this.emitReleaseRegister(literal.dest)
        return printed
    }

    /* 表达式 → String（返回一个自带计数的引用）：
     *   整数/无符号 → 运行时 itoa；浮点 → rt_float_text（按位传 float64）；
     *   布尔 → "true"/"false"；字符串借用的补 retain；
     *   类/容器 → 调用 toString；其余给占位文本。 */
    emitTextValue(expression: ExprNode): int {
        var value = this.lowerExpression(expression)
        var value_type = this.context.nodeType(expression.nodeId)
        if value_type == nil {
            return this.emitConstString("")
        }
        if value_type.isStringType() {
            if !this.ownsResult(expression) {
                this.emitRetainRegister(value)
            }
            return value
        }
        if value_type.isAny() && expression is CallExpr {
            /* Object / any 接收者的方法调用拿不到静态返回类型：调用结果本身就是文本 */
            if !this.ownsResult(expression) {
                this.emitRetainRegister(value)
            }
            return value
        }
        return this.emitTextValueFrom(value, value_type)
    }

    /* 已降级的值 → String（返回自带计数的引用）：
     *   整数 → 运行时 itoa；浮点 → rt_float_text（按位传 float64）；
     *   布尔 → "true"/"false"；类/容器 → toString；
     *   泛型形参 / any → 运行期按值分派（rt_value_text）。 */
    emitTextValueFrom(value: int, value_type: TypeInfo): int {
        if value_type == nil {
            return this.emitConstString("")
        }
        if value_type.isStringType() {
            this.emitRetainRegister(value)
            return value
        }
        if value_type.isFloat() {
            var bits_arguments: Vector<int> = []
            bits_arguments.push(value)
            return this.emitRuntimeHelper("rt_float_text", bits_arguments)
        }
        if value_type.name == "bool" {
            return this.emitBoolText(value)
        }
        if value_type.isInteger() {
            var convert = MirInstr.make(MirOpcode.MoConvert)
            convert.dest = this.newRegister()
            convert.src1 = value
            convert.intValue = 2
            this.push(convert)
            return convert.dest
        }
        if value_type.isBoxedValue || value_type.isAny() {
            var unknown_text: Vector<int> = []
            unknown_text.push(value)
            return this.emitRuntimeHelper("rt_value_text", unknown_text)
        }
        if value_type.classInfo != nil {
            /* 对象 → 文本：按类 id 派发到 toString（没有实现就退回类名） */
            return this.lowerObjectReflection(value, "toString")
        }
        return this.emitConstString("<object>")
    }

    /* 布尔 → "true"/"false"（两个常量字符串只有一条分支会被执行） */
    emitBoolText(value: int): int {
        var dest = this.newRegister()
        var false_label = this.newLabel("bool_text_false")
        var end_label = this.newLabel("bool_text_end")
        var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
        branch.src1 = value
        branch.target = false_label
        this.push(branch)
        var true_text = this.emitConstString("true")
        var move_true = MirInstr.make(MirOpcode.MoMove)
        move_true.dest = dest
        move_true.src1 = true_text
        this.push(move_true)
        var jump_end = MirInstr.make(MirOpcode.MoJump)
        jump_end.target = end_label
        this.push(jump_end)
        this.emitLabel(false_label)
        var false_text = this.emitConstString("false")
        var move_false = MirInstr.make(MirOpcode.MoMove)
        move_false.dest = dest
        move_false.src1 = false_text
        this.push(move_false)
        this.emitLabel(end_label)
        return dest
    }

    lowerTernary(expression: TernaryExpr): int {
        var dest = this.newRegister()
        var else_label = this.newLabel("ternary_else")
        var end_label = this.newLabel("ternary_end")
        var condition = this.lowerExpression(expression.condition)
        var branch = MirInstr.make(MirOpcode.MoJumpIfZero)
        branch.src1 = condition
        branch.target = else_label
        this.push(branch)
        var then_value = this.lowerExpression(expression.thenExpr)
        var move_then = MirInstr.make(MirOpcode.MoMove)
        move_then.dest = dest
        move_then.src1 = then_value
        this.push(move_then)
        var jump_end = MirInstr.make(MirOpcode.MoJump)
        jump_end.target = end_label
        this.push(jump_end)
        this.emitLabel(else_label)
        var else_value = this.lowerExpression(expression.elseExpr)
        var move_else = MirInstr.make(MirOpcode.MoMove)
        move_else.dest = dest
        move_else.src1 = else_value
        this.push(move_else)
        this.emitLabel(end_label)
        return dest
    }

    /* x++ / ++x：读、加一、写回；返回值取决于是前缀还是后缀。 */
    lowerIncDec(expression: ExprNode, operand: ExprNode, operator_text: string,
                is_postfix: bool): int {
        var old_value = this.lowerExpression(operand)
        var one = this.emitConstInt(1)
        var updated: int = 0
        if operator_text == "++" {
            updated = this.emitBinary(MirOpcode.MoAdd, old_value, one)
        } else {
            updated = this.emitBinary(MirOpcode.MoSub, old_value, one)
        }
        if operand is IdentifierExpr {
            var target_symbol = this.context.nodeSymbol(operand.nodeId)
            if target_symbol != nil && target_symbol.mirRegister >= 0 {
                var move = MirInstr.make(MirOpcode.MoMove)
                move.dest = target_symbol.mirRegister
                move.src1 = updated
                this.push(move)
            }
        }
        if is_postfix {
            return old_value
        }
        return updated
    }
}

/* 二元运算符 → MIR 操作码；0 表示不支持。 */
export function mir_binary_opcode(operator_text: string): int {
    if operator_text == "+" {
        return MirOpcode.MoAdd
    }
    if operator_text == "-" {
        return MirOpcode.MoSub
    }
    if operator_text == "*" {
        return MirOpcode.MoMul
    }
    if operator_text == "/" {
        return MirOpcode.MoDiv
    }
    if operator_text == "%" {
        return MirOpcode.MoMod
    }
    if operator_text == "&" {
        return MirOpcode.MoBitAnd
    }
    if operator_text == "|" {
        return MirOpcode.MoBitOr
    }
    if operator_text == "^" {
        return MirOpcode.MoBitXor
    }
    if operator_text == "<<" {
        return MirOpcode.MoShl
    }
    if operator_text == ">>" {
        return MirOpcode.MoShr
    }
    if operator_text == "==" || operator_text == "!=" || operator_text == "<" ||
       operator_text == "<=" || operator_text == ">" || operator_text == ">=" {
        return MirOpcode.MoCompare
    }
    return 0
}

export function mir_compare_code(operator_text: string): int {
    if operator_text == "==" {
        return MirCompareOp.McEq
    }
    if operator_text == "!=" {
        return MirCompareOp.McNe
    }
    if operator_text == "<" {
        return MirCompareOp.McLt
    }
    if operator_text == "<=" {
        return MirCompareOp.McLe
    }
    if operator_text == ">" {
        return MirCompareOp.McGt
    }
    if operator_text == ">=" {
        return MirCompareOp.McGe
    }
    return MirCompareOp.McEq
}

export function compound_base_operator(operator_text: string): string {
    if operator_text == "+=" {
        return "+"
    }
    if operator_text == "-=" {
        return "-"
    }
    if operator_text == "*=" {
        return "*"
    }
    if operator_text == "/=" {
        return "/"
    }
    if operator_text == "%=" {
        return "%"
    }
    if operator_text == "&=" {
        return "&"
    }
    if operator_text == "|=" {
        return "|"
    }
    if operator_text == "^=" {
        return "^"
    }
    return ""
}

/* 一元字符串比较类方法 → MIR 操作码；0 表示不是这一类。 */
export function string_unary_opcode(method_name: string): int {
    if method_name == "equals" {
        return MirOpcode.MoStringEquals
    }
    if method_name == "startsWith" {
        return MirOpcode.MoStringStartsWith
    }
    if method_name == "endsWith" {
        return MirOpcode.MoStringEndsWith
    }
    if method_name == "indexOf" {
        return MirOpcode.MoStringIndexOf
    }
    return 0
}

/* 函数符号名：runtime 不加包前缀，其余包用 <包>_<名>，统一 _YI_F_ 前缀。 */
export function mir_function_symbol(package_name: string, name: string): string {
    return "_YI_F_" + symbol_segment(package_name, name)
}

/* 顶层函数可以重载（同名不同形参类型）：符号名必须带上形参类型签名，
 * 否则两个 show(...) 共用一个符号，链接后只剩一个函数体。
 * 无参函数不加后缀，保证 main / init / 运行时工具的符号名保持稳定。 */
export function mir_function_symbol_of(symbol: Symbol): string {
    if symbol == nil {
        return "_YI_F_"
    }
    var base = mir_function_symbol(symbol.packageName, symbol.name)
    /* runtime 的函数由后端按硬编码名字直接调用（rt_obj_alloc / rt_alloc ...），
     * 且 runtime 里没有重载，所以不加形参签名后缀。 */
    if symbol.packageName == "runtime" {
        return base
    }
    if symbol.type == nil || symbol.type.parameterTypes.length == 0 {
        return base
    }
    var suffix = ""
    for parameter_type in symbol.type.parameterTypes {
        var type_name = "any"
        if parameter_type != nil {
            type_name = parameter_type.name
        }
        var clean = ""
        var index = 0
        while index < type_name.length {
            var code = type_name.charCodeAt(index)
            var keep = (code >= 'a' && code <= 'z') || (code >= 'A' && code <= 'Z') ||
                       (code >= '0' && code <= '9')
            if keep {
                clean = clean + type_name.substring(index, 1)
            } else {
                clean = clean + "_"
            }
            index += 1
        }
        suffix = suffix + "_" + clean
    }
    return base + "$" + suffix
}

/* 模块级 init 函数符号名：追加源文件路径后缀以唯一化（同包多文件同名 init）。
 * 必须与 buildFunction / 入口桩调用保持一致，否则链接未定义。 */
export function mir_init_symbol(package_name: string, name: string, source_path: string): string {
    return "_YI_F_" + init_symbol_segment(package_name, name, source_path)
}

/* 某个 init 符号的最终名字：同一文件里可以重复定义多个 init（`function init()`
 * 允许重复），必须再按声明行号区分，否则三个 init 共用一个函数体。 */
export function mir_init_symbol_of(symbol: Symbol): string {
    var line = 0
    if symbol != nil && symbol.declaration != nil && symbol.declaration.location != nil {
        line = symbol.declaration.location.line
    }
    return mir_init_symbol(symbol.packageName, symbol.name, symbol.sourcePath) +
           "$" + (string)line
}

/* 方法符号名：_YI_M_<包>_<类>_<方法>（与运行时/调试器的命名约定一致）。 */
export function mir_method_symbol(package_name: string, class_name: string, method_name: string): string {
    return "_YI_M_" + symbol_segment(package_name, class_name + "_" + method_name)
}

/* 属性访问器的方法名：get/set 同名（`get c` 与 `set c`），符号必须区分开，
 * 否则两个方法共用 _YI_M_<类>_c，链接后只剩一个函数体 —— 读属性会去调 setter。 */
export function mir_accessor_method_name(symbol: Symbol): string {
    if symbol == nil {
        return ""
    }
    var declaration = symbol.declaration
    if declaration != nil && declaration is MethodDeclNode {
        var method_decl = declaration as MethodDeclNode
        if method_decl.accessorKind == AccessorKind.AkGetter {
            return symbol.name + "$get"
        }
        if method_decl.accessorKind == AccessorKind.AkSetter {
            return symbol.name + "$set"
        }
    }
    return symbol.name
}

/* 原生数组的元素字节宽度：1/2/4/8（与 runtime.Array 的 esz 约定一致）。
 * POD 结构体元素是内联值，宽度是 sizeof(结构体)。 */
export function native_element_size(element_type: TypeInfo): int {
    if element_type == nil {
        return 8
    }
    if element_type.isClassType() && element_type.classInfo != nil &&
       element_type.classInfo.isPodStruct() && element_type.classInfo.objectSize > 0 {
        return element_type.classInfo.objectSize
    }
    var name = element_type.name
    if name == "byte" || name == "uint8" || name == "int8" || name == "bool" {
        return 1
    }
    if name == "uint16" || name == "int16" {
        return 2
    }
    if name == "uint32" || name == "int32" {
        return 4
    }
    return 8
}
