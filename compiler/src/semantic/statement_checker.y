// ============================================================================
// compiler / semantic —— 语句检查
//
// 负责：块作用域、局部变量/解构声明、控制流（if/while/for/foreach/switch）、
//       return/break/continue/throw、try/catch/finally、defer/using/unsafe。
//
// 与表达式检查的分工：
//   * 本文件只决定"语句是否合法、引入哪些符号"，表达式类型交给 ExpressionChecker；
//   * 每个新块都创建 Scope，离开即回收（局部符号不会泄漏到外层）。
// ============================================================================

class StatementChecker {
    var context: SemanticContext
    var expressions: ExpressionChecker
    var typeResolver: TypeResolver

    init(context: SemanticContext) {
        this.context = context
        this.expressions = nil
        this.typeResolver = nil
    }

    errorAt(node: AstNode, code: string, message: string): void {
        var line = 1
        var column = 1
        if node != nil && node.location != nil {
            line = node.location.line
            column = node.location.column
        }
        this.context.bag.error(this.context.currentSource, line, column, code, message)
    }

    anyType(): TypeInfo {
        return this.context.types.anyType()
    }

    intType(): TypeInfo {
        return this.context.types.primitive("int")
    }

    voidType(): TypeInfo {
        return this.context.types.voidType()
    }

    /* 块：create_scope 为 true 时新建作用域（函数体由调用方先建好参数作用域）。 */
    checkBlock(block: BlockStmt, create_scope: bool): void {
        if block == nil {
            return
        }
        if create_scope {
            this.context.pushScope()
        }
        for statement in block.statements {
            this.checkStatement(statement)
        }
        if create_scope {
            this.context.popScope()
        }
    }

    checkStatement(statement: StmtNode): void {
        if statement == nil {
            return
        }
        if statement is VarDeclStmt {
            this.checkVarDeclaration(statement as VarDeclStmt)
            return
        }
        if statement is TupleVarDeclStmt {
            this.checkTupleVarDeclaration(statement as TupleVarDeclStmt)
            return
        }
        if statement is ExprStmt {
            this.expressions.checkExpression((statement as ExprStmt).expression, nil)
            return
        }
        if statement is BlockStmt {
            this.checkBlock(statement as BlockStmt, true)
            return
        }
        if statement is IfStmt {
            this.checkIf(statement as IfStmt)
            return
        }
        if statement is WhileStmt {
            this.checkWhile(statement as WhileStmt)
            return
        }
        if statement is ForStmt {
            this.checkFor(statement as ForStmt)
            return
        }
        if statement is ForeachStmt {
            this.checkForeach(statement as ForeachStmt)
            return
        }
        if statement is SwitchStmt {
            this.checkSwitch(statement as SwitchStmt)
            return
        }
        if statement is ReturnStmt {
            this.checkReturn(statement as ReturnStmt)
            return
        }
        if statement is BreakStmt {
            if this.context.loopDepth <= 0 {
                this.errorAt(statement, "S0080", "break 只能出现在循环中")
            }
            return
        }
        if statement is ContinueStmt {
            if this.context.loopDepth <= 0 {
                this.errorAt(statement, "S0081", "continue 只能出现在循环中")
            }
            return
        }
        if statement is ThrowStmt {
            this.expressions.checkExpression((statement as ThrowStmt).value, nil)
            return
        }
        if statement is TryStmt {
            this.checkTry(statement as TryStmt)
            return
        }
        if statement is DeferStmt {
            this.checkStatement((statement as DeferStmt).body)
            return
        }
        if statement is UsingStmt {
            this.checkUsing(statement as UsingStmt)
            return
        }
        if statement is UnsafeStmt {
            this.checkBlock((statement as UnsafeStmt).body, true)
            return
        }
    }

    /* 局部变量声明 */
    checkVarDeclaration(statement: VarDeclStmt): void {
        var declared_type: TypeInfo = nil
        if statement.declaredType != nil {
            var empty: Map<string, TypeInfo> = this.context.typeParameters
            declared_type = this.typeResolver.resolveTypeRef(statement.declaredType, empty)
        }
        var initializer_type: TypeInfo = nil
        if statement.initializer != nil {
            initializer_type = this.expressions.checkExpression(statement.initializer, declared_type)
        }
        var final_type = declared_type
        if final_type == nil {
            final_type = initializer_type
        }
        if final_type == nil {
            this.errorAt(statement, "S0082", "变量 '" + statement.name + "' 必须有类型或初始值")
            final_type = this.anyType()
        }
        if declared_type != nil && initializer_type != nil &&
           !declared_type.isAssignableFrom(initializer_type) {
            this.errorAt(statement, "S0083", "无法把 '" + initializer_type.name +
                         "' 赋给 '" + declared_type.name + "'")
        }
        this.defineLocal(statement.name, final_type, statement.isMutable, statement.isWeak,
                         statement, statement.nodeId)
    }

    defineLocal(name: string, type_info: TypeInfo, is_mutable: bool, is_weak: bool,
                declaration: AstNode, node_id: int): Symbol {
        var symbol = new Symbol(name, SymbolKind.SkLocal)
        symbol.type = type_info
        symbol.isMutable = is_mutable
        symbol.isWeak = is_weak
        symbol.declaration = declaration
        symbol.packageName = this.context.currentPackage
        symbol.sourcePath = this.context.currentSource
        if !this.context.currentScope.define(symbol) {
            this.errorAt(declaration, "S0084", "同一作用域内重复定义 '" + name + "'")
        }
        if node_id > 0 {
            this.context.setNodeSymbol(node_id, symbol)
        }
        this.context.setNodeType(node_id, type_info)
        return symbol
    }

    /* 解构声明：var (a, b) = expr */
    checkTupleVarDeclaration(statement: TupleVarDeclStmt): void {
        var tuple_type = this.expressions.checkExpression(statement.initializer, nil)
        var element_type = this.unwrapElementType(tuple_type)
        var symbols: Vector<Symbol> = []
        for name in statement.names {
            symbols.add(this.defineLocal(name, element_type, true, false, statement, 0))
        }
        /* MIR 阶段要按顺序给每个名字分配 vreg：把符号列表挂在语句节点上 */
        this.context.tupleSymbols.set(statement.nodeId, symbols)
    }

    /* 容器/数组/字符串的元素类型；无法确定时返回 any。 */
    unwrapElementType(container_type: TypeInfo): TypeInfo {
        if container_type == nil {
            return this.anyType()
        }
        if container_type.isNativeArray() {
            if container_type.elementType != nil {
                return container_type.elementType
            }
            return this.anyType()
        }
        if container_type.isClassType() {
            if container_type.typeArguments.length > 0 {
                return container_type.typeArguments[0]
            }
        }
        return this.anyType()
    }

    checkIf(statement: IfStmt): void {
        var condition_type = this.expressions.checkExpression(statement.condition, nil)
        if !condition_type.isBool() && !condition_type.isAny() {
            this.errorAt(statement.condition, "S0085", "if 条件必须是布尔表达式")
        }
        this.checkBlock(statement.thenBranch, true)
        if statement.elseBranch != nil {
            if statement.elseBranch is IfStmt {
                this.checkStatement(statement.elseBranch)
            } else if statement.elseBranch is BlockStmt {
                this.checkBlock(statement.elseBranch as BlockStmt, true)
            }
        }
    }

    checkWhile(statement: WhileStmt): void {
        var condition_type = this.expressions.checkExpression(statement.condition, nil)
        if !condition_type.isBool() && !condition_type.isAny() {
            this.errorAt(statement.condition, "S0086", "while 条件必须是布尔表达式")
        }
        this.context.loopDepth += 1
        this.checkBlock(statement.body, true)
        this.context.loopDepth -= 1
    }

    checkFor(statement: ForStmt): void {
        this.context.pushScope()
        if statement.initializer != nil {
            this.checkStatement(statement.initializer)
        }
        if statement.condition != nil {
            var condition_type = this.expressions.checkExpression(statement.condition, nil)
            if !condition_type.isBool() && !condition_type.isAny() {
                this.errorAt(statement.condition, "S0087", "for 条件必须是布尔表达式")
            }
        }
        if statement.update != nil {
            this.expressions.checkExpression(statement.update, nil)
        }
        this.context.loopDepth += 1
        this.checkBlock(statement.body, true)
        this.context.loopDepth -= 1
        this.context.popScope()
    }

    checkForeach(statement: ForeachStmt): void {
        var iterable_type = this.expressions.checkExpression(statement.iterable, nil)
        var key_type = this.anyType()
        var value_type = this.anyType()
        if iterable_type.isNativeArray() {
            value_type = this.unwrapElementType(iterable_type)
        } else if iterable_type.isClassType() {
            var class_name = iterable_type.classInfo.name
            if class_name == "Map" {
                if iterable_type.typeArguments.length >= 2 {
                    key_type = iterable_type.typeArguments[0]
                    value_type = iterable_type.typeArguments[1]
                }
            } else if class_name == "Set" || class_name == "Vector" || class_name == "List" {
                value_type = this.unwrapElementType(iterable_type)
            }
        } else if iterable_type.isInteger() {
            /* for i in 0..n：区间遍历，元素是 int */
            value_type = this.intType()
        } else if iterable_type.isStringType() {
            value_type = this.intType()
        } else if !iterable_type.isAny() {
            this.errorAt(statement, "S0088", "类型 '" + iterable_type.name + "' 不支持 for-in 遍历")
        }
        this.context.pushScope()
        if statement.keyName.length > 0 {
            this.context.foreachKeySymbols.set(
                statement.nodeId,
                this.defineLocal(statement.keyName, key_type, false, false, statement, 0))
        }
        if statement.valueName.length > 0 {
            this.context.foreachValueSymbols.set(
                statement.nodeId,
                this.defineLocal(statement.valueName, value_type, false, false, statement, 0))
        }
        this.context.loopDepth += 1
        this.checkBlock(statement.body, true)
        this.context.loopDepth -= 1
        this.context.popScope()
    }

    checkSwitch(statement: SwitchStmt): void {
        var subject_type = this.expressions.checkExpression(statement.subject, nil)
        if !subject_type.isInteger() && !subject_type.isStringType() && !subject_type.isAny() {
            this.errorAt(statement, "S0089", "switch 只能是整数或字符串")
        }
        for case_node in statement.cases {
            for value in case_node.values {
                var value_type = this.expressions.checkExpression(value, subject_type)
                if !subject_type.isAssignableFrom(value_type) &&
                   !value_type.isAssignableFrom(subject_type) {
                    this.errorAt(value, "S0090", "case 值类型 '" + value_type.name +
                                 "' 与 switch 表达式类型 '" + subject_type.name + "' 不一致")
                }
            }
            this.checkBlock(case_node.body, true)
        }
        if statement.defaultBody != nil {
            this.checkBlock(statement.defaultBody, true)
        }
    }

    checkReturn(statement: ReturnStmt): void {
        var expected_type = this.context.currentReturnType
        if statement.value == nil {
            if expected_type != nil && !expected_type.isVoid() {
                this.errorAt(statement, "S0091", "函数需要返回 '" + expected_type.name + "'，实际没有返回值")
            }
            return
        }
        var value_type = this.expressions.checkExpression(statement.value, expected_type)
        if expected_type == nil || expected_type.isVoid() {
            this.errorAt(statement, "S0092", "void 函数不能返回值")
            return
        }
        if !expected_type.isAssignableFrom(value_type) {
            this.errorAt(statement, "S0093", "返回值类型 '" + value_type.name +
                         "' 与函数返回类型 '" + expected_type.name + "' 不兼容")
        }
    }

    checkTry(statement: TryStmt): void {
        this.checkBlock(statement.tryBody, true)
        for catch_clause in statement.catches {
            this.context.pushScope()
            if catch_clause.variableName.length > 0 {
                var error_type = this.anyType()
                if catch_clause.errorType != nil {
                    var empty: Map<string, TypeInfo> = this.context.typeParameters
                    error_type = this.typeResolver.resolveTypeRef(catch_clause.errorType, empty)
                    /* 记下 catch 的类型，MIR 阶段据此生成"异常对象是否属于该类型"的判定 */
                    if error_type.isClassType() && error_type.classInfo != nil {
                        this.context.setNodeClass(catch_clause.nodeId, error_type.classInfo)
                    }
                }
                this.defineLocal(catch_clause.variableName, error_type, false, false,
                                 catch_clause, catch_clause.nodeId)
            }
            this.checkBlock(catch_clause.body, false)
            this.context.popScope()
        }
        if statement.finallyBody != nil {
            this.checkBlock(statement.finallyBody, true)
        }
    }

    checkUsing(statement: UsingStmt): void {
        /* `using r = expr`（省略块）：资源变量属于所在作用域，
         * 由作用域退出时的清理负责释放；`using r = expr { ... }` 才另开作用域。 */
        if statement.body == nil {
            this.checkVarDeclaration(statement.declaration)
            return
        }
        this.context.pushScope()
        this.checkVarDeclaration(statement.declaration)
        this.checkBlock(statement.body, true)
        this.context.popScope()
    }

    /* 函数/方法体检查：先建立参数作用域，并设置返回类型上下文。 */
    checkFunctionBody(symbol: Symbol, declaration: FunctionDeclNode): void {
        if declaration == nil || declaration.body == nil {
            return
        }
        this.context.pushScope()
        for parameter in declaration.parameters {
            var parameter_type = this.context.nodeType(parameter.nodeId)
            if parameter_type == nil {
                parameter_type = this.anyType()
            }
            /* 可变参数在函数体内是 Vector<元素类型>（可 length / 下标遍历） */
            if parameter.isVariadic {
                var vector_class = this.context.findClass("Vector")
                if vector_class != nil {
                    var element_types: Vector<TypeInfo> = []
                    element_types.add(parameter_type)
                    parameter_type = this.context.types.classType(vector_class, element_types)
                }
            }
            var parameter_symbol = new Symbol(parameter.name, SymbolKind.SkParameter)
            parameter_symbol.type = parameter_type
            parameter_symbol.isMutable = true
            parameter_symbol.declaration = parameter
            parameter_symbol.packageName = this.context.currentPackage
            parameter_symbol.sourcePath = this.context.currentSource
            if !this.context.currentScope.define(parameter_symbol) {
                this.errorAt(parameter, "S0084", "参数名重复 '" + parameter.name + "'")
            }
            this.context.setNodeSymbol(parameter.nodeId, parameter_symbol)
        }
        var saved_return_type = this.context.currentReturnType
        var return_type = this.voidType()
        if symbol != nil && symbol.type != nil && symbol.type.returnType != nil {
            return_type = symbol.type.returnType
        }
        this.context.currentReturnType = return_type
        this.checkBlock(declaration.body, false)
        this.context.currentReturnType = saved_return_type
        this.context.popScope()
    }
}
