// ============================================================================
// compiler / semantic —— 表达式检查
//
// 输入：语法树表达式节点 + 期望类型（可选，用于字面量/数组字面量推断）
// 输出：表达式类型，写入 context.nodeTypes[nodeId]
//
// 分工：
//   * 本文件负责字面量、一元/二元/三元、赋值、强转、is/as、sizeof、
//     取地址/解引用、自增自减、lambda、字面量容器、区间、常量折叠；
//   * 成员访问 / 下标 / 调用 / new 交给 AccessChecker（避免单文件过大，
//     也把"重载解析"这类复杂逻辑单独隔离）。
//
// 常量折叠只处理整数与布尔（浮点不折叠），并写入 context 的常量表供
// 后续 MIR 优化与数组长度计算使用。
// ============================================================================

import "frontend" { AddressOfExpr, ArrayLiteralExpr, AsExpr, AssignExpr, AstNode, BinaryExpr, BlockStmt, BoolLiteralExpr, CallExpr, CastExpr, CharacterLiteralExpr, DeferStmt, DereferenceExpr, ExprNode, FloatLiteralExpr, ForStmt, ForeachStmt, IdentifierExpr, IfStmt, IndexExpr, IntLiteralExpr, IsExpr, LambdaExpr, MapLiteralExpr, MemberExpr, NewExpr, NilLiteralExpr, PostfixIncDecExpr, PrefixIncDecExpr, ReturnStmt, SizeofExpr, StmtNode, StringLiteralExpr, StructLiteralExpr, SuperExpr, SwitchStmt, TernaryExpr, ThisExpr, TryStmt, UnaryExpr, UnsafeStmt, UsingStmt, WhileStmt }

export class ExpressionChecker {
    var context: SemanticContext
    var accessChecker: AccessChecker
    var statementChecker: StatementChecker
    /* 仅当当前位置是调用实参时为 true：lambda 只能作为调用实参传递，
     * 不能赋值给变量/字段、作为返回值或单独出现在其它表达式中。 */
    var lambdaAllowed: bool = false

    init(context: SemanticContext) {
        this.context = context
        this.accessChecker = nil
        this.statementChecker = nil
    }

    errorAt(node: AstNode, code: string, message: string) {
        var line = 1
        var column = 1
        if node != nil && node.location != nil {
            line = node.location.line
            column = node.location.column
        }
        this.context.bag.error(this.context.currentSource, line, column, code, message)
    }

    intType(): TypeInfo {
        return this.context.types.primitive("int")
    }

    boolType(): TypeInfo {
        return this.context.types.primitive("bool")
    }

    floatType(): TypeInfo {
        return this.context.types.primitive("float64")
    }

    stringType(): TypeInfo {
        return this.context.types.stringType()
    }

    anyType(): TypeInfo {
        return this.context.types.anyType()
    }

    /* 表达式入口 */
    checkExpression(expression: ExprNode, expected: TypeInfo): TypeInfo {
        if expression == nil {
            return this.context.types.voidType()
        }
        /* 允许标记只对当前这一层表达式生效：实参里的嵌套表达式需要重新
         * 获得允许（例如把 lambda 传给内层调用才会置位）。 */
        var allow_lambda = this.lambdaAllowed
        this.lambdaAllowed = false
        if expression is LambdaExpr && !allow_lambda {
            this.errorAt(expression, "S0096",
                         "lambda 只能作为调用实参传递，不能赋值给变量或单独使用")
        }
        var result = this.checkInner(expression, expected)
        this.lambdaAllowed = allow_lambda
        if result == nil {
            result = this.anyType()
        }
        this.context.setNodeType(expression.nodeId, result)
        return result
    }

    checkInner(expression: ExprNode, expected: TypeInfo): TypeInfo {
        if expression is IntLiteralExpr {
            var int_literal = expression as IntLiteralExpr
            this.context.setNodeConstant(expression.nodeId, int_literal.value)
            return this.intType()
        }
        if expression is FloatLiteralExpr {
            return this.floatType()
        }
        if expression is StringLiteralExpr {
            return this.stringType()
        }
        if expression is CharacterLiteralExpr {
            var char_literal = expression as CharacterLiteralExpr
            this.context.setNodeConstant(expression.nodeId, char_literal.value)
            return this.intType()
        }
        if expression is BoolLiteralExpr {
            var bool_literal = expression as BoolLiteralExpr
            var bool_value = 0
            if bool_literal.value {
                bool_value = 1
            }
            this.context.setNodeConstant(expression.nodeId, bool_value)
            return this.boolType()
        }
        if expression is NilLiteralExpr {
            return this.context.types.nilType()
        }
        if expression is IdentifierExpr {
            return this.checkIdentifier(expression as IdentifierExpr)
        }
        if expression is ThisExpr {
            if this.context.currentClass == nil {
                this.errorAt(expression, "S0040", "this 只能出现在类成员中")
                return this.anyType()
            }
            return this.context.types.classType(this.context.currentClass, [])
        }
        if expression is SuperExpr {
            if this.context.currentClass == nil || this.context.currentClass.baseClass == nil {
                this.errorAt(expression, "S0041", "super 只能出现在有父类的类成员中")
                return this.anyType()
            }
            return this.context.types.classType(this.context.currentClass.baseClass, [])
        }
        if expression is BinaryExpr {
            return this.checkBinary(expression as BinaryExpr)
        }
        if expression is UnaryExpr {
            return this.checkUnary(expression as UnaryExpr)
        }
        if expression is TernaryExpr {
            return this.checkTernary(expression as TernaryExpr, expected)
        }
        if expression is AssignExpr {
            return this.checkAssign(expression as AssignExpr)
        }
        if expression is CastExpr {
            return this.checkCast(expression as CastExpr)
        }
        if expression is IsExpr {
            return this.checkIs(expression as IsExpr)
        }
        if expression is AsExpr {
            return this.checkAs(expression as AsExpr)
        }
        if expression is SizeofExpr {
            return this.checkSizeof(expression as SizeofExpr)
        }
        if expression is AddressOfExpr {
            return this.checkAddressOf(expression as AddressOfExpr)
        }
        if expression is DereferenceExpr {
            return this.checkDereference(expression as DereferenceExpr)
        }
        if expression is PrefixIncDecExpr {
            return this.checkIncDec(expression as PrefixIncDecExpr)
        }
        if expression is PostfixIncDecExpr {
            return this.checkIncDec(expression as PostfixIncDecExpr)
        }
        if expression is LambdaExpr {
            return this.checkLambda(expression as LambdaExpr, expected)
        }
        if expression is ArrayLiteralExpr {
            return this.checkArrayLiteral(expression as ArrayLiteralExpr, expected)
        }
        if expression is MapLiteralExpr {
            return this.checkMapLiteral(expression as MapLiteralExpr, expected)
        }
        if expression is StructLiteralExpr {
            return this.checkStructLiteral(expression as StructLiteralExpr)
        }
        /* 访问类表达式委托给 AccessChecker */
        if this.accessChecker != nil {
            if expression is CallExpr {
                return this.accessChecker.checkCall(expression as CallExpr, expected)
            }
            if expression is MemberExpr {
                return this.accessChecker.checkMember(expression as MemberExpr, expected)
            }
            if expression is IndexExpr {
                return this.accessChecker.checkIndex(expression as IndexExpr, expected)
            }
            if expression is NewExpr {
                return this.accessChecker.checkNew(expression as NewExpr, expected)
            }
        }
        this.errorAt(expression, "S0042", "无法识别的表达式 '" + expression.describe() + "'")
        return this.anyType()
    }

    /* ---------------------------------------------------------------- 标识符 */

    checkIdentifier(expression: IdentifierExpr): TypeInfo {
        var symbol = this.context.currentScope.lookup(expression.name)
        if symbol != nil {
            this.context.setNodeSymbol(expression.nodeId, symbol)
            if symbol.type == nil {
                return this.anyType()
            }
            return symbol.type
        }
        /* 枚举成员裸写（EnumName.Member 由成员访问处理） */
        this.errorAt(expression, "S0020", "未定义的标识符 '" + expression.name + "'")
        return this.anyType()
    }

    /* ---------------------------------------------------------------- 二元 */

    checkBinary(expression: BinaryExpr): TypeInfo {
        var operator_text = expression.operatorText
        var left_type = this.checkExpression(expression.left, nil)
        var right_type = this.checkExpression(expression.right, nil)

        /* 常量折叠：整数/布尔运算，浮点不折叠 */
        if this.context.isNodeConstant(expression.left.nodeId) &&
           this.context.isNodeConstant(expression.right.nodeId) &&
           left_type.isInteger() && right_type.isInteger() {
            var folded = this.foldInteger(operator_text,
                                          this.context.nodeConstant(expression.left.nodeId),
                                          this.context.nodeConstant(expression.right.nodeId))
            if folded != nil {
                this.context.setNodeConstant(expression.nodeId, folded[0])
                if folded[1] == 1 {
                    return this.boolType()
                }
                return this.intType()
            }
        }

        if operator_text == "&&" || operator_text == "||" {
            this.requireBool(expression.left, left_type)
            this.requireBool(expression.right, right_type)
            return this.boolType()
        }
        if operator_text == "==" || operator_text == "!=" {
            /* 引用类型允许与 nil 比较；其余要求可赋值兼容 */
            if !left_type.isAssignableFrom(right_type) && !right_type.isAssignableFrom(left_type) &&
               !left_type.isNil() && !right_type.isNil() {
                this.errorAt(expression, "S0021", "无法比较的类型 '" + left_type.name +
                             "' 与 '" + right_type.name + "'")
            }
            return this.boolType()
        }
        if operator_text == "<" || operator_text == "<=" || operator_text == ">" ||
           operator_text == ">=" {
            /* 泛型参数（类型擦除后是装箱值）无法静态判定宽度：比较交给运行期按
             * 标签处理，与 `a > b` 在 T 上的语义一致。 */
            if left_type.isTypeParameter() || right_type.isTypeParameter() ||
               left_type.isAny() || right_type.isAny() {
                return this.boolType()
            }
            if !left_type.isNumeric() || !right_type.isNumeric() {
                if !left_type.isStringType() || !right_type.isStringType() {
                    this.errorAt(expression, "S0022", "比较运算需要数值或字符串操作数")
                }
            }
            return this.boolType()
        }
        if operator_text == "+" {
            /* 指针算术：p ± n → Ptr<T>；p - q → int */
            if left_type.isPointer() && right_type.isInteger() {
                return left_type
            }
            if left_type.isInteger() && right_type.isPointer() {
                return right_type
            }
            if left_type.isPointer() && right_type.isPointer() {
                return this.intType()
            }
            /* 字符串拼接：任一侧是字符串（另一侧按 toString 处理） */
            if left_type.isStringType() || right_type.isStringType() {
                return this.stringType()
            }
            if left_type.isNativeArray() && right_type.isNativeArray() {
                return left_type
            }
            return this.numericResult(expression, left_type, right_type)
        }
        if operator_text == "-" || operator_text == "*" || operator_text == "/" ||
           operator_text == "%" {
            return this.numericResult(expression, left_type, right_type)
        }
        /* 位运算 */
        if !left_type.isInteger() || !right_type.isInteger() {
            this.errorAt(expression, "S0023", "位运算需要整数操作数")
        }
        return this.intType()
    }

    numericResult(expression: ExprNode, left_type: TypeInfo, right_type: TypeInfo): TypeInfo {
        /* 泛型参数（擦除成装箱值）与 any 不参与静态数值检查：
         * 运行期按装箱标签取值，spec 里 `maxOf<T>` / `Map<K,V>` 的算术都靠这条。 */
        if left_type.isTypeParameter() || right_type.isTypeParameter() ||
           left_type.isAny() || right_type.isAny() {
            if left_type.isFloat() || right_type.isFloat() {
                return this.floatType()
            }
            return this.intType()
        }
        if !left_type.isNumeric() || !right_type.isNumeric() {
            this.errorAt(expression, "S0024", "算术运算需要数值操作数，实际是 '" +
                         left_type.name + "' 与 '" + right_type.name + "'")
            return this.intType()
        }
        if left_type.isFloat() || right_type.isFloat() {
            return this.floatType()
        }
        return this.intType()
    }

    requireBool(node: ExprNode, type: TypeInfo) {
        if type == nil {
            return
        }
        if !type.isBool() && !type.isAny() && !type.isTypeParameter() {
            this.errorAt(node, "S0025", "需要布尔表达式，实际是 '" + type.name + "'")
        }
    }

    /* 返回 [值, 是否布尔]；不支持折叠返回 nil。 */
    foldInteger(operator_text: string, left: int, right: int): Vector<int> {
        if operator_text == "+" {
            return self_int_pair(left + right, 0)
        }
        if operator_text == "-" {
            return self_int_pair(left - right, 0)
        }
        if operator_text == "*" {
            return self_int_pair(left * right, 0)
        }
        if operator_text == "/" {
            if right == 0 {
                return nil
            }
            return self_int_pair(left / right, 0)
        }
        if operator_text == "%" {
            if right == 0 {
                return nil
            }
            /* 用减法表达式求余：self-host 的上一代编译器把 `%` 降级成无符号
             * div，负数被除数会直接 #DE（SIGFPE）。这里绕开它，语义相同
             * （C 语义：余数符号跟随被除数）。 */
            return self_int_pair(left - (left / right) * right, 0)
        }
        if operator_text == "&" {
            return self_int_pair(left & right, 0)
        }
        if operator_text == "|" {
            return self_int_pair(left | right, 0)
        }
        if operator_text == "^" {
            return self_int_pair(left ^ right, 0)
        }
        if operator_text == "<<" {
            return self_int_pair(left << right, 0)
        }
        if operator_text == ">>" {
            return self_int_pair(left >> right, 0)
        }
        if operator_text == "==" {
            var equal_value = 0
            if left == right {
                equal_value = 1
            }
            return self_int_pair(equal_value, 1)
        }
        if operator_text == "!=" {
            var not_equal_value = 0
            if left != right {
                not_equal_value = 1
            }
            return self_int_pair(not_equal_value, 1)
        }
        if operator_text == "<" {
            var less_value = 0
            if left < right {
                less_value = 1
            }
            return self_int_pair(less_value, 1)
        }
        if operator_text == "<=" {
            var less_equal_value = 0
            if left <= right {
                less_equal_value = 1
            }
            return self_int_pair(less_equal_value, 1)
        }
        if operator_text == ">" {
            var greater_value = 0
            if left > right {
                greater_value = 1
            }
            return self_int_pair(greater_value, 1)
        }
        if operator_text == ">=" {
            var greater_equal_value = 0
            if left >= right {
                greater_equal_value = 1
            }
            return self_int_pair(greater_equal_value, 1)
        }
        return nil
    }

    /* ---------------------------------------------------------------- 一元 */

    checkUnary(expression: UnaryExpr): TypeInfo {
        var operand_type = this.checkExpression(expression.operand, nil)
        if expression.operatorText == "!" {
            this.requireBool(expression.operand, operand_type)
            /* 常量取反 */
            if this.context.isNodeConstant(expression.operand.nodeId) {
                var value = this.context.nodeConstant(expression.operand.nodeId)
                var inverted = 0
                if value == 0 {
                    inverted = 1
                }
                this.context.setNodeConstant(expression.nodeId, inverted)
            }
            return this.boolType()
        }
        if expression.operatorText == "-" {
            if !operand_type.isNumeric() {
                this.errorAt(expression, "S0026", "取负需要数值操作数")
            }
            if operand_type.isFloat() {
                return this.floatType()
            }
            if this.context.isNodeConstant(expression.operand.nodeId) {
                this.context.setNodeConstant(expression.nodeId,
                                             -this.context.nodeConstant(expression.operand.nodeId))
            }
            return this.intType()
        }
        if expression.operatorText == "~" {
            if !operand_type.isInteger() {
                this.errorAt(expression, "S0027", "按位取反需要整数操作数")
            }
            return this.intType()
        }
        return operand_type
    }

    checkTernary(expression: TernaryExpr, expected: TypeInfo): TypeInfo {
        var condition_type = this.checkExpression(expression.condition, this.boolType())
        this.requireBool(expression.condition, condition_type)
        var then_type = this.checkExpression(expression.thenExpr, expected)
        var else_type = this.checkExpression(expression.elseExpr, expected)
        if then_type.sameAs(else_type) {
            return then_type
        }
        if then_type.isAssignableFrom(else_type) {
            return then_type
        }
        if else_type.isAssignableFrom(then_type) {
            return else_type
        }
        if expected != nil && expected.isAssignableFrom(then_type) && expected.isAssignableFrom(else_type) {
            return expected
        }
        this.errorAt(expression, "S0028", "三元表达式的两个分支类型不兼容：'" +
                     then_type.name + "' 与 '" + else_type.name + "'")
        return then_type
    }

    /* ---------------------------------------------------------------- 赋值 */

    checkAssign(expression: AssignExpr): TypeInfo {
        var target_type = this.checkExpression(expression.target, nil)
        var value_type = this.checkExpression(expression.value, target_type)
        if !this.isLValue(expression.target) {
            this.errorAt(expression, "S0029", "赋值目标不是可写的左值")
        }
        if !this.isWritable(expression.target) {
            this.errorAt(expression, "S0031", "不可变变量/不可写字段不能赋值")
        }
        if expression.operatorText != "=" && !target_type.isNumeric() && !target_type.isStringType() {
            this.errorAt(expression, "S0032", "复合赋值需要数值或字符串目标")
        }
        if !target_type.isAssignableFrom(value_type) {
            this.errorAt(expression, "S0033", "无法把 '" + value_type.name +
                         "' 赋值给 '" + target_type.name + "'")
        }
        return target_type
    }

    isLValue(expression: ExprNode): bool {
        if expression is IdentifierExpr {
            var identifier = expression as IdentifierExpr
            var symbol = this.context.currentScope.lookup(identifier.name)
            return symbol != nil && symbol.isVariable()
        }
        if expression is MemberExpr {
            return true
        }
        if expression is IndexExpr {
            return true
        }
        if expression is DereferenceExpr {
            return true
        }
        return false
    }

    isWritable(expression: ExprNode): bool {
        if expression is IdentifierExpr {
            var identifier = expression as IdentifierExpr
            var symbol = this.context.currentScope.lookup(identifier.name)
            if symbol == nil {
                return false
            }
            if symbol.kind == SymbolKind.SkGlobal || symbol.kind == SymbolKind.SkLocal ||
               symbol.kind == SymbolKind.SkParameter || symbol.kind == SymbolKind.SkField {
                return symbol.isMutable
            }
            return true
        }
        return true
    }

    /* ---------------------------------------------------------------- 强转 / 判定 */

    checkCast(expression: CastExpr): TypeInfo {
        var operand_type = this.checkExpression(expression.operand, nil)
        var empty: Map<string, TypeInfo> = this.context.typeParameters
        var target_type = this.context.types.voidType()
        if this.statementChecker != nil {
            target_type = this.statementChecker.typeResolver.resolveTypeRef(expression.targetType, empty)
        }
        if !cast_is_allowed(operand_type, target_type) {
            this.errorAt(expression, "S0034", "不支持从 '" + operand_type.name +
                         "' 转换到 '" + target_type.name + "'")
        }
        return target_type
    }

    checkIs(expression: IsExpr): TypeInfo {
        this.checkExpression(expression.operand, nil)
        var empty: Map<string, TypeInfo> = this.context.typeParameters
        var target_type = this.context.types.voidType()
        if this.statementChecker != nil {
            target_type = this.statementChecker.typeResolver.resolveTypeRef(expression.targetType, empty)
        }
        if target_type.isClassType() {
            this.context.setNodeClass(expression.nodeId, target_type.classInfo)
        }
        return this.boolType()
    }

    checkAs(expression: AsExpr): TypeInfo {
        this.checkExpression(expression.operand, nil)
        var empty: Map<string, TypeInfo> = this.context.typeParameters
        var target_type = this.context.types.voidType()
        if this.statementChecker != nil {
            target_type = this.statementChecker.typeResolver.resolveTypeRef(expression.targetType, empty)
        }
        if target_type.isClassType() {
            this.context.setNodeClass(expression.nodeId, target_type.classInfo)
        }
        return target_type
    }

    /* 结构体字面量：字段名必须存在且不重复，值的类型要能赋给字段类型 */
    checkStructLiteral(expression: StructLiteralExpr): TypeInfo {
        var class_info = this.context.lookupClass(expression.typeName,
                                                  this.context.currentPackage,
                                                  this.context.currentSource)
        if class_info != nil {
            this.context.reportCrossPackageExport(class_info.isExported, class_info.packageName,
                                                  class_info.name, this.context.currentSource,
                                                  expression)
        }
        if class_info == nil {
            this.errorAt(expression, "S0070", "未定义的结构体类型 '" + expression.typeName + "'")
            return this.anyType()
        }
        if !class_info.isStruct() {
            this.errorAt(expression, "S0071", "类型 '" + expression.typeName +
                         "' 不是结构体，不能用结构体字面量初始化")
            return this.anyType()
        }
        this.context.setNodeClass(expression.nodeId, class_info)
        for entry in expression.fields {
            var field = class_info.findField(entry.name)
            if field == nil {
                this.errorAt(entry, "S0072", "结构体 '" + class_info.name +
                             "' 没有字段 '" + entry.name + "'")
                continue
            }
            var value_type = this.checkExpression(entry.value, field.type)
            if field.type != nil && !field.type.isAssignableFrom(value_type) {
                this.errorAt(entry, "S0073", "字段 '" + entry.name + "' 需要 '" +
                             field.type.name + "'，实际是 '" + value_type.name + "'")
            }
        }
        return this.context.types.classType(class_info, this.emptyTypeArguments())
    }

    emptyTypeArguments(): Vector<TypeInfo> {
        var out: Vector<TypeInfo> = []
        return out
    }

    checkSizeof(expression: SizeofExpr): TypeInfo {        var empty: Map<string, TypeInfo> = this.context.typeParameters
        var target_type = this.context.types.voidType()
        if this.statementChecker != nil {
            target_type = this.statementChecker.typeResolver.resolveTypeRef(expression.targetType, empty)
        }
        var size = target_type.width
        if target_type.isClassType() && target_type.classInfo != nil {
            size = target_type.classInfo.objectSize
        }
        /* 定长数组 T[N]：sizeof 就是 N * sizeof(T)（内联、无对象头） */
        if target_type.isNativeArray() && target_type.fixedLength >= 0 &&
           target_type.elementType != nil {
            size = target_type.fixedLength * target_type.elementType.width
        }
        this.context.setNodeConstant(expression.nodeId, size)
        return this.intType()
    }

    checkAddressOf(expression: AddressOfExpr): TypeInfo {
        var operand_type = this.checkExpression(expression.operand, nil)
        if !this.isLValue(expression.operand) {
            this.errorAt(expression, "S0035", "取地址需要可寻址的左值")
        }
        /* &a（a 是 T[N] / T[]）得到指向首元素的 Ptr<T>，与 C 数组退化一致 */
        if operand_type.isNativeArray() && operand_type.elementType != nil {
            return this.context.types.pointerType(operand_type.elementType)
        }
        return this.context.types.pointerType(operand_type)
    }

    checkDereference(expression: DereferenceExpr): TypeInfo {
        var operand_type = this.checkExpression(expression.operand, nil)
        if !operand_type.isPointer() {
            this.errorAt(expression, "S0036", "解引用需要指针类型，实际是 '" + operand_type.name + "'")
            return this.anyType()
        }
        if operand_type.elementType == nil {
            return this.anyType()
        }
        return operand_type.elementType
    }

    checkIncDec(expression: ExprNode): TypeInfo {
        var operand: ExprNode = nil
        if expression is PrefixIncDecExpr {
            operand = (expression as PrefixIncDecExpr).operand
        } else if expression is PostfixIncDecExpr {
            operand = (expression as PostfixIncDecExpr).operand
        }
        var operand_type = this.checkExpression(operand, nil)
        if !this.isLValue(operand) {
            this.errorAt(expression, "S0037", "自增/自减需要左值")
        }
        if !operand_type.isNumeric() {
            this.errorAt(expression, "S0038", "自增/自减需要数值操作数")
        }
        return operand_type
    }

    /* ---------------------------------------------------------------- lambda */

    /* 参数类型来自调用上下文（期望的函数类型），返回类型从表达式体或
     * return 语句自动推导；lambda 自身不能声明任何类型。 */
    checkLambda(expression: LambdaExpr, expected: TypeInfo): TypeInfo {
        this.context.pushScope()
        var expected_parameters: Vector<TypeInfo> = nil
        var expected_return: TypeInfo = nil
        if expected != nil && expected.isFunction() {
            expected_parameters = expected.parameterTypes
            expected_return = expected.returnType
        }
        var parameter_types: Vector<TypeInfo> = []
        var has_any_parameter = false
        var parameter_index = 0
        for parameter in expression.parameters {
            var parameter_type = this.anyType()
            if expected_parameters != nil && parameter_index < expected_parameters.length &&
               expected_parameters[parameter_index] != nil {
                parameter_type = expected_parameters[parameter_index]
            }
            if parameter_type.isAny() {
                has_any_parameter = true
            }
            parameter_types.push(parameter_type)
            var symbol = new Symbol(parameter.name, SymbolKind.SkParameter)
            symbol.type = parameter_type
            symbol.isMutable = true
            symbol.declaration = parameter
            symbol.sourcePath = this.context.currentSource
            this.context.currentScope.define(symbol)
            /* 绑定形参节点 → 符号：MIR 降级靠它给形参分配寄存器。
             * 以前漏了这一步，闭包体里读形参一律报"暂不支持读取"。 */
            this.context.setNodeSymbol(parameter.nodeId, symbol)
            this.context.setNodeType(parameter.nodeId, parameter_type)
            parameter_index += 1
        }
        var return_type = this.context.types.voidType()
        if expression.isExpressionBody && expression.body is BlockStmt {
            var short_block = expression.body as BlockStmt
            if short_block.statements.length == 1 && short_block.statements[0] is ReturnStmt {
                var short_return = short_block.statements[0] as ReturnStmt
                if short_return.value != nil {
                    return_type = this.checkExpression(short_return.value, expected_return)
                }
            }
        } else if expression.body != nil && expression.body is BlockStmt {
            var saved_return_type = this.context.currentReturnType
            var probe_return = expected_return
            if probe_return == nil {
                probe_return = this.anyType()
            }
            this.context.currentReturnType = probe_return
            if this.statementChecker != nil {
                this.statementChecker.checkBlock(expression.body as BlockStmt, false)
            }
            var return_expr = this.findReturnExpression(expression.body)
            if return_expr != nil {
                var actual_return = this.context.nodeType(return_expr.nodeId)
                if actual_return != nil {
                    return_type = actual_return
                }
            }
            this.context.currentReturnType = saved_return_type
        }
        /* 参数类型尚未从调用上下文确定时，any 参数下的返回值也可能是多态的
         * （例如 a + v 可能是 int 也可能是 string）：先保留 any，待选定候选
         * 后由 refineLambda 用具体参数类型重算。 */
        if expected_parameters == nil && has_any_parameter {
            return_type = this.anyType()
        }
        this.context.popScope()
        return this.context.types.functionType(parameter_types, return_type)
    }

    /* 选出调用目标后，用候选形参类型细化 lambda 的参数类型并重新推导返回值。 */
    refineLambda(expression: LambdaExpr, expected: TypeInfo) {
        if expression == nil || expected == nil || !expected.isFunction() {
            return
        }
        var expected_parameters = expected.parameterTypes
        if expected_parameters == nil ||
           expected_parameters.length != expression.parameters.length {
            return
        }
        this.context.pushScope()
        var parameter_types: Vector<TypeInfo> = []
        var parameter_index = 0
        for parameter in expression.parameters {
            var parameter_type = expected_parameters[parameter_index]
            if parameter_type == nil {
                parameter_type = this.anyType()
            }
            parameter_types.push(parameter_type)
            var symbol = this.context.nodeSymbol(parameter.nodeId)
            if symbol == nil {
                symbol = new Symbol(parameter.name, SymbolKind.SkParameter)
                symbol.declaration = parameter
                symbol.sourcePath = this.context.currentSource
                symbol.isMutable = true
            }
            symbol.type = parameter_type
            this.context.currentScope.define(symbol)
            this.context.setNodeSymbol(parameter.nodeId, symbol)
            this.context.setNodeType(parameter.nodeId, parameter_type)
            parameter_index += 1
        }
        var expected_return = expected.returnType
        var return_type = this.context.types.voidType()
        if expression.isExpressionBody && expression.body is BlockStmt {
            var short_block = expression.body as BlockStmt
            if short_block.statements.length == 1 && short_block.statements[0] is ReturnStmt {
                var short_return = short_block.statements[0] as ReturnStmt
                if short_return.value != nil {
                    return_type = this.checkExpression(short_return.value, expected_return)
                }
            }
        } else if expression.body != nil && expression.body is BlockStmt {
            var saved_return_type = this.context.currentReturnType
            var probe_return = expected_return
            if probe_return == nil {
                probe_return = this.anyType()
            }
            this.context.currentReturnType = probe_return
            if this.statementChecker != nil {
                this.statementChecker.checkBlock(expression.body as BlockStmt, false)
            }
            var return_expr = this.findReturnExpression(expression.body)
            if return_expr != nil {
                var actual_return = this.context.nodeType(return_expr.nodeId)
                if actual_return != nil {
                    return_type = actual_return
                }
            }
            this.context.currentReturnType = saved_return_type
        }
        this.context.popScope()
        this.context.setNodeType(expression.nodeId,
                                 this.context.types.functionType(parameter_types, return_type))
    }

    /* 递归扫描块内第一条带值的 return，用于推导块体 lambda 的返回类型。 */
    findReturnExpression(statement: StmtNode): ExprNode {
        if statement == nil {
            return nil
        }
        if statement is ReturnStmt {
            return (statement as ReturnStmt).value
        }
        if statement is BlockStmt {
            for child in (statement as BlockStmt).statements {
                var found = this.findReturnExpression(child)
                if found != nil {
                    return found
                }
            }
            return nil
        }
        if statement is IfStmt {
            var if_statement = statement as IfStmt
            var then_found = this.findReturnExpression(if_statement.thenBranch)
            if then_found != nil {
                return then_found
            }
            return this.findReturnExpression(if_statement.elseBranch)
        }
        if statement is WhileStmt {
            return this.findReturnExpression((statement as WhileStmt).body)
        }
        if statement is ForStmt {
            return this.findReturnExpression((statement as ForStmt).body)
        }
        if statement is ForeachStmt {
            return this.findReturnExpression((statement as ForeachStmt).body)
        }
        if statement is SwitchStmt {
            var switch_statement = statement as SwitchStmt
            for switch_case in switch_statement.cases {
                var case_found = this.findReturnExpression(switch_case.body)
                if case_found != nil {
                    return case_found
                }
            }
            return this.findReturnExpression(switch_statement.defaultBody)
        }
        if statement is TryStmt {
            var try_statement = statement as TryStmt
            var try_found = this.findReturnExpression(try_statement.tryBody)
            if try_found != nil {
                return try_found
            }
            for catch_clause in try_statement.catches {
                var catch_found = this.findReturnExpression(catch_clause.body)
                if catch_found != nil {
                    return catch_found
                }
            }
            return this.findReturnExpression(try_statement.finallyBody)
        }
        if statement is UsingStmt {
            return this.findReturnExpression((statement as UsingStmt).body)
        }
        if statement is UnsafeStmt {
            return this.findReturnExpression((statement as UnsafeStmt).body)
        }
        if statement is DeferStmt {
            return this.findReturnExpression((statement as DeferStmt).body)
        }
        return nil
    }

    /* ---------------------------------------------------------------- 字面量容器 */

    checkArrayLiteral(expression: ArrayLiteralExpr, expected: TypeInfo): TypeInfo {
        var element_type = this.anyType()
        if expression.elements.length > 0 {
            /* 以第一个元素为基准，其余必须可赋值兼容 */
            element_type = this.checkExpression(expression.elements[0], nil)
            var index = 1
            while index < expression.elements.length {
                var next_type = this.checkExpression(expression.elements[index], element_type)
                if !element_type.isAssignableFrom(next_type) {
                    if next_type.isAssignableFrom(element_type) {
                        element_type = next_type
                    } else {
                        this.errorAt(expression, "S0043", "数组字面量元素类型不一致：'" +
                                     element_type.name + "' 与 '" + next_type.name + "'")
                    }
                }
                index += 1
            }
        }
        /* 期望是原生数组时优先满足 */
        if expected != nil && expected.isNativeArray() {
            return expected
        }
        var vector_class = this.context.findClass("Vector")
        if vector_class != nil {
            var type_arguments: Vector<TypeInfo> = []
            type_arguments.push(element_type)
            return this.context.types.classType(vector_class, type_arguments)
        }
        return expected
    }

    checkMapLiteral(expression: MapLiteralExpr, expected: TypeInfo): TypeInfo {
        var key_type = this.anyType()
        var value_type = this.anyType()
        if expression.entries.length > 0 {
            key_type = this.checkExpression(expression.entries[0].key, nil)
            value_type = this.checkExpression(expression.entries[0].value, nil)
        }
        for entry in expression.entries {
            this.checkExpression(entry.key, key_type)
            this.checkExpression(entry.value, value_type)
        }
        if expected != nil && expected.isClassType() {
            return expected
        }
        var map_class = this.context.findClass("Map")
        if map_class != nil {
            var type_arguments: Vector<TypeInfo> = []
            type_arguments.push(key_type)
            type_arguments.push(value_type)
            return this.context.types.classType(map_class, type_arguments)
        }
        return this.anyType()
    }

}

/* 整型常量折叠结果：[值, 是否布尔]。 */
export function self_int_pair(value: int, is_bool: int): Vector<int> {
    var out: Vector<int> = []
    out.push(value)
    out.push(is_bool)
    return out
}

/* 强转是否允许（宽表：数值↔数值、指针↔整数、string↔数值/布尔、any↔任意、类之间）。 */
export function cast_is_allowed(from_type: TypeInfo, to_type: TypeInfo): bool {
    if from_type == nil || to_type == nil {
        return true
    }
    if from_type.sameAs(to_type) {
        return true
    }
    if to_type.isAny() || from_type.isAny() {
        return true
    }
    if to_type.isNumeric() && (from_type.isNumeric() || from_type.isStringType()) {
        return true
    }
    if to_type.isStringType() {
        return true
    }
    /* 引用值（对象/数组/字符串）与整数之间的位直通转换 */
    if to_type.isInteger() && (from_type.isReferenceType() || from_type.isPointer()) {
        return true
    }
    /* 函数值（闭包 = 代码指针 + 环境指针）与整数之间的位直通 */
    if to_type.isInteger() && from_type.isFunction() {
        return true
    }
    if to_type.isFunction() && (from_type.isInteger() || from_type.isFunction()) {
        return true
    }
    if from_type.isTypeParameter() || to_type.isTypeParameter() {
        return true
    }
    if to_type.isPointer() || from_type.isPointer() {
        return true
    }
    if to_type.isClassType() || from_type.isClassType() {
        return true
    }
    return false
}
