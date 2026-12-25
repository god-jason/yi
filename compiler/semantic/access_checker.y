// ============================================================================
// compiler / semantic —— 成员访问 / 下标 / 调用 / new
//
// 单独成文件的原因：这四类表达式共享"先确定接收者类型，再在类信息里查成员，
// 最后做重载解析"的流程，集中在 AccessChecker 里可以避免 ExpressionChecker
// 膨胀成上千行，也便于后续替换重载策略。
//
// 模块成员（fs.exists / strconv.atoi）通过 import 别名表解析；
// 类名.成员 解析为静态成员或枚举成员；
// 其余按实例成员处理（字段 / 方法 / 属性访问器）。
// ============================================================================

import "frontend" { AccessorKind, ArgumentNode, ArrayTypeRef, AstNode, CallExpr, FunctionDeclNode, IdentifierExpr, IndexExpr, LambdaExpr, MemberExpr, NewExpr, SuperExpr, Visibility }

export class AccessChecker {
    var context: SemanticContext
    var expressions: ExpressionChecker
    var typeResolver: TypeResolver

    init(context: SemanticContext) {
        this.context = context
        this.expressions = nil
        this.typeResolver = nil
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

    /* 访问控制（规范 7.2）：默认 public；protected 限包内；private 限当前文件。
     * 越界访问报 S0080。 */
    checkAccess(symbol: Symbol, node: AstNode) {
        if symbol == nil {
            return
        }
        if symbol.visibility == Visibility.VtPrivate || symbol.isPrivate {
            if symbol.sourcePath.length > 0 && symbol.sourcePath != this.context.currentSource {
                this.errorAt(node, "S0080", "成员 '" + symbol.name +
                             "' 是 private，只在声明它的文件内可见")
            }
            return
        }
        if symbol.visibility == Visibility.VtProtected {
            if symbol.packageName.length > 0 && symbol.packageName != this.context.currentPackage {
                this.errorAt(node, "S0080", "成员 '" + symbol.name + "' 是 protected，只在包 '" +
                             symbol.packageName + "' 内可见")
            }
        }
    }

    stringType(): TypeInfo {
        return this.context.types.stringType()
    }

    anyType(): TypeInfo {
        return this.context.types.anyType()
    }

    classTypeOf(class_info: ClassInfo): TypeInfo {
        var type_arguments: Vector<TypeInfo> = []
        return this.context.types.classType(class_info, type_arguments)
    }

    /* ---------------------------------------------------------------- 成员访问 */

    checkMember(member: MemberExpr, expected: TypeInfo): TypeInfo {
        /* 1) 模块别名：必须先 import "包"，只接受本文件的导入别名表 */
        if member.receiver is IdentifierExpr {
            var receiver_name = (member.receiver as IdentifierExpr).name
            var imported_package = ""
            if !this.isShadowedName(receiver_name) {
                imported_package = this.context.lookupImport(this.context.currentSource, receiver_name)
            }
            if imported_package.length > 0 {
                var module_member = this.resolveModuleMember(imported_package, member)
                if module_member != nil {
                    return module_member
                }
            }
            /* 2) 类名：静态字段 / 静态方法 / 枚举成员 */
            var class_info = this.findClassByName(receiver_name, member.receiver)
            if class_info != nil {
                this.context.setNodeStaticClass(member.receiver.nodeId, class_info)
                return this.resolveStaticMember(class_info, member)
            }
        }
        /* 3) 实例成员 / 模块.类 的链式静态成员。
         * 注意顺序：接收者表达式必须先检查，否则"模块.类.成员"里的
         * nodeClass 还没被写入（旧实现在这一步读到 nil，链式枚举访问失败）。 */
        var receiver_type = this.expressions.checkExpression(member.receiver, nil)
        var referenced_class = this.context.nodeStaticClass(member.receiver.nodeId)
        if referenced_class != nil {
            return this.resolveStaticMember(referenced_class, member)
        }
        return this.resolveInstanceMember(receiver_type, member)
    }

    findClassByName(name: string, node: AstNode): ClassInfo {
        var found = this.context.lookupClass(name, this.context.currentPackage,
                                             this.context.currentSource)
        if found != nil {
            this.context.reportCrossPackageExport(found.isExported, found.packageName,
                                                  found.name, this.context.currentSource, node)
        }
        return found
    }

    /* 接收者标识符是否被局部变量/参数/全局变量遮蔽：`var fs = File.open(p)`
     * 之后 `fs.read(buf)` 是实例方法调用，不能当成模块别名 fs。 */
    isShadowedName(name: string): bool {
        var symbol = this.context.lookupSymbol(name)
        if symbol == nil {
            return false
        }
        if symbol.kind == SymbolKind.SkLocal || symbol.kind == SymbolKind.SkParameter ||
           symbol.kind == SymbolKind.SkGlobal || symbol.kind == SymbolKind.SkField {
            return true
        }
        return false
    }

    resolveModuleMember(package_name: string, member: MemberExpr): TypeInfo {
        var qualified = qualify_name(package_name, member.memberName)
        if this.context.globalFunctions.has(qualified) {
            var function_symbol = this.context.globalFunctions[qualified]
            this.context.reportCrossPackageExport(function_symbol.isExported,
                                                  function_symbol.packageName,
                                                  function_symbol.name,
                                                  this.context.currentSource, member)
            this.context.setNodeSymbol(member.nodeId, function_symbol)
            this.checkAccess(function_symbol, member)
            if function_symbol.type == nil {
                return this.anyType()
            }
            return function_symbol.type
        }
        if this.context.globalVariables.has(qualified) {
            var global_symbol = this.context.globalVariables[qualified]
            this.context.reportCrossPackageExport(global_symbol.isExported,
                                                  global_symbol.packageName,
                                                  global_symbol.name,
                                                  this.context.currentSource, member)
            this.context.setNodeSymbol(member.nodeId, global_symbol)
            this.checkAccess(global_symbol, member)
            if global_symbol.type == nil {
                return this.anyType()
            }
            return global_symbol.type
        }
        if this.context.classMap.has(qualified) {
            var class_info = this.context.classMap[qualified]
            this.context.reportCrossPackageExport(class_info.isExported, class_info.packageName,
                                                  class_info.name, this.context.currentSource, member)
            this.context.setNodeClass(member.nodeId, class_info)
            /* 同时标记为"类型引用"：后续 .静态成员 按静态解析 */
            this.context.setNodeStaticClass(member.nodeId, class_info)
            return this.classTypeOf(class_info)
        }
        this.errorAt(member, "S0050", "模块 '" + package_name + "' 中没有成员 '" +
                     member.memberName + "'")
        return this.anyType()
    }

    resolveStaticMember(class_info: ClassInfo, member: MemberExpr): TypeInfo {
        /* 枚举成员：Color.Red */
        if class_info.isEnum() {
            if class_info.enumValues.has(member.memberName) {
                this.context.setNodeConstant(member.nodeId, class_info.enumValues[member.memberName])
                return this.intType()
            }
            this.errorAt(member, "S0051", "枚举 '" + class_info.name + "' 中没有成员 '" +
                         member.memberName + "'")
            return this.intType()
        }
        /* 静态字段 */
        var field = class_info.findField(member.memberName)
        if field != nil && field.isStatic {
            if field.symbol != nil {
                this.context.setNodeSymbol(member.nodeId, field.symbol)
                this.checkAccess(field.symbol, member)
                if field.symbol.type != nil {
                    return field.symbol.type
                }
            }
            if field.type != nil {
                return field.type
            }
            return this.anyType()
        }
        /* 静态方法 */
        var methods = class_info.findMethods(member.memberName)
        var index = 0
        while index < methods.length {
            if methods[index].isStatic {
                this.context.setNodeSymbol(member.nodeId, methods[index].symbol)
                this.checkAccess(methods[index].symbol, member)
                if methods[index].symbol.type != nil {
                    return methods[index].symbol.type
                }
                return this.anyType()
            }
            index += 1
        }
        this.errorAt(member, "S0052", "类型 '" + class_info.name + "' 中没有静态成员 '" +
                     member.memberName + "'")
        return this.anyType()
    }

    resolveInstanceMember(receiver_type: TypeInfo, member: MemberExpr): TypeInfo {
        var member_name = member.memberName
        /* 容器/字符串/数组的长度属性：直接读对象头 len */
        if member_name == "length" && this.isContainerLike(receiver_type) {
            return this.intType()
        }
        if receiver_type.isAny() || receiver_type.isTypeParameter() {
            /* 动态类型：成员在运行期查找，语义层不报错 */
            return this.anyType()
        }
        if receiver_type.isPointer() {
            /* 指针字段访问 p.f：等价 (*p).f */
            if receiver_type.elementType != nil && receiver_type.elementType.isClassType() {
                return this.resolveFieldOrMethod(receiver_type.elementType.classInfo, member)
            }
            this.errorAt(member, "S0053", "指针元素类型没有成员 '" + member_name + "'")
            return this.anyType()
        }
        if receiver_type.isStringType() {
            var string_class = this.context.findClass("String")
            if string_class != nil {
                return this.resolveFieldOrMethod(string_class, member)
            }
            this.errorAt(member, "S0054", "字符串没有成员 '" + member_name + "'")
            return this.anyType()
        }
        if receiver_type.isNativeArray() {
            /* 原生数组的内部字段（运行时容器实现会直接读） */
            if member_name == "data" || member_name == "cap" ||
               member_name == "esz" || member_name == "etag" {
                return this.intType()
            }
            this.errorAt(member, "S0055", "原生数组只有 length/data/cap 属性，不能访问 '" +
                         member_name + "'")
            return this.anyType()
        }
        if receiver_type.isClassType() {
            return this.resolveFieldOrMethod(receiver_type.classInfo, member)
        }
        this.errorAt(member, "S0056", "类型 '" + receiver_type.name + "' 没有成员 '" + member_name + "'")
        return this.anyType()
    }

    resolveFieldOrMethod(class_info: ClassInfo, member: MemberExpr): TypeInfo {
        /* 属性访问器优先（get name()） */
        var getter = this.findGetter(class_info, member.memberName)
        if getter != nil {
            this.context.setNodeSymbol(member.nodeId, getter.symbol)
            this.checkAccess(getter.symbol, member)
            if getter.symbol.type != nil {
                return getter.symbol.type.returnType
            }
            return this.anyType()
        }
        var field = class_info.findField(member.memberName)
        if field != nil && !field.isStatic {
            if field.symbol != nil {
                this.context.setNodeSymbol(member.nodeId, field.symbol)
                this.checkAccess(field.symbol, member)
                if field.symbol.type != nil {
                    return field.symbol.type
                }
            }
            if field.type != nil {
                return field.type
            }
            return this.anyType()
        }
        var methods = class_info.findMethods(member.memberName)
        if methods.length > 0 {
            this.context.setNodeSymbol(member.nodeId, methods[0].symbol)
            this.checkAccess(methods[0].symbol, member)
            if methods[0].symbol.type != nil {
                return methods[0].symbol.type
            }
            return this.anyType()
        }
        this.errorAt(member, "S0057", "类型 '" + class_info.name + "' 没有成员 '" +
                     member.memberName + "'")
        return this.anyType()
    }

    findGetter(class_info: ClassInfo, member_name: string): MethodInfo {
        var methods = class_info.findMethods(member_name)
        var index = 0
        while index < methods.length {
            if methods[index].accessorKind == AccessorKind.AkGetter {
                return methods[index]
            }
            index += 1
        }
        return nil
    }

    isContainerLike(type_info: TypeInfo): bool {
        if type_info == nil {
            return false
        }
        if type_info.isNativeArray() || type_info.isStringType() {
            return true
        }
        if type_info.isClassType() {
            var name = type_info.classInfo.name
            return name == "Vector" || name == "List" || name == "Map" || name == "Set" ||
                   name == "Buffer" || name == "Array"
        }
        return false
    }

    /* ---------------------------------------------------------------- 下标 */

    checkIndex(expression: IndexExpr, expected: TypeInfo): TypeInfo {
        var receiver_type = this.expressions.checkExpression(expression.receiver, nil)
        /* Map 的下标是键类型，容器/数组/字符串是整数 */
        var index_expected = this.intType()
        var is_map_index = false
        if receiver_type.isClassType() && receiver_type.classInfo.name == "Map" &&
           receiver_type.typeArguments.length >= 1 {
            index_expected = receiver_type.typeArguments[0]
            is_map_index = true
        }
        var index_type = this.expressions.checkExpression(expression.index, index_expected)
        /* 接收者类型未知（any / 泛型参数 / 泛型擦除后的 Map）时无法静态判定下标种类，
         * 交给运行期按容器规则处理；Map 字面量的键允许任意类型。 */
        var receiver_is_dynamic = receiver_type.isAny() || receiver_type.isTypeParameter() ||
                                  receiver_type.name.indexOf("Map") >= 0 ||
                                  receiver_type.classInfo == nil
        if !is_map_index && !receiver_is_dynamic && !index_type.isInteger() &&
           !index_type.isAny() && !index_type.isTypeParameter() {
            this.errorAt(expression.index, "S0058", "下标必须是整数，实际是 '" + index_type.name + "'")
        }
        if receiver_type.isNativeArray() {
            if receiver_type.elementType != nil {
                return receiver_type.elementType
            }
            return this.anyType()
        }
        if receiver_type.isPointer() {
            if receiver_type.elementType != nil {
                return receiver_type.elementType
            }
            return this.anyType()
        }
        if receiver_type.isStringType() {
            return this.intType()
        }
        if receiver_type.isAny() || receiver_type.isTypeParameter() {
            return this.anyType()
        }
        if receiver_type.isClassType() {
            var class_info = receiver_type.classInfo
            if receiver_type.typeArguments.length >= 2 {
                /* Map<K,V> 下标返回 V；Set 不会带两个实参 */
                return receiver_type.typeArguments[1]
            }
            if receiver_type.typeArguments.length == 1 {
                return receiver_type.typeArguments[0]
            }
            if class_info.name == "Buffer" {
                return this.intType()
            }
            this.errorAt(expression, "S0059", "类型 '" + receiver_type.name + "' 不支持下标访问")
            return this.anyType()
        }
        this.errorAt(expression, "S0059", "类型 '" + receiver_type.name + "' 不支持下标访问")
        return this.anyType()
    }

    /* ---------------------------------------------------------------- new */

    checkNew(expression: NewExpr, expected: TypeInfo): TypeInfo {
        if expression.targetType is ArrayTypeRef {
            var array_ref = expression.targetType as ArrayTypeRef
            var empty: Map<string, TypeInfo> = this.context.typeParameters
            var element_type = this.typeResolver.resolveTypeRef(array_ref.elementType, empty)
            var length = array_ref.fixedLength
            if length < 0 && expression.arguments.length > 0 {
                var length_expr = expression.arguments[0].value
                var length_type = this.expressions.checkExpression(length_expr, this.intType())
                if !length_type.isInteger() {
                    this.errorAt(length_expr, "S0060", "数组长度必须是整数")
                }
                /* 注意：`new T[](n)` 无论 n 是不是常量，结果都是**堆上的动态数组**
                 * （长度存在对象头的 +32），类型必须保持 fixedLength = -1；
                 * 只有源码里写 `new T[N]`（类型里带长度）才是定长内联数组。 */
            }
            return this.context.types.nativeArrayType(element_type, length)
        }
        var empty_type: Map<string, TypeInfo> = this.context.typeParameters
        var object_type = this.typeResolver.resolveTypeRef(expression.targetType, empty_type)
        /* new String() / new string()：字符串是运行时内建类，直接按 string 类型处理 */
        if object_type.isStringType() {
            return object_type
        }
        if !object_type.isClassType() {
            this.errorAt(expression, "S0061", "new 的目标必须是类或数组")
            return this.anyType()
        }
        var class_info = object_type.classInfo
        var constructor = class_info.findConstructor()
        var argument_types = this.checkArgumentExpressions(expression.arguments)
        if constructor != nil {
            this.refineLambdaArguments(constructor.symbol, expression.arguments, argument_types)
            this.checkArgumentsAgainst(constructor.symbol, argument_types, expression)
        } else if argument_types.length > 0 {
            this.errorAt(expression, "S0062", "类 '" + class_info.name + "' 没有构造函数")
        }
        this.context.setNodeClass(expression.nodeId, class_info)
        /* POD 结构体没有构造函数：new Struct 在堆上分配裸结构体（无对象头），
         * 返回指向它的 Ptr<Struct>（见语言规范 8.3）。 */
        if constructor == nil && class_info.isPodStruct() {
            return this.context.types.pointerType(object_type)
        }
        return object_type
    }

    /* ---------------------------------------------------------------- 调用 */

    checkCall(call: CallExpr, expected: TypeInfo): TypeInfo {
        var callee = call.callee
        if callee is SuperExpr {
            return this.checkSuperConstructorCall(call)
        }
        if callee is IdentifierExpr {
            return this.checkIdentifierCall(call, callee as IdentifierExpr)
        }
        if callee is MemberExpr {
            return this.checkMemberCall(call, callee as MemberExpr)
        }
        /* 其他可调用值：函数类型 / 闭包变量 */
        var callee_type = this.expressions.checkExpression(callee, nil)
        var argument_types = this.checkArgumentExpressions(call.arguments)
        if callee_type.isFunction() {
            this.refineLambdaByType(callee_type, call.arguments)
            this.checkArgumentTypes(callee_type, argument_types, call)
            if callee_type.returnType != nil {
                return callee_type.returnType
            }
            return this.context.types.voidType()
        }
        if callee_type.isAny() || callee_type.isTypeParameter() {
            return this.anyType()
        }
        this.errorAt(call, "S0063", "表达式不可调用（类型 '" + callee_type.name + "'）")
        return this.anyType()
    }

    /* super(...)：调用父类构造函数，返回 void。 */
    checkSuperConstructorCall(call: CallExpr): TypeInfo {
        if this.context.currentClass == nil || this.context.currentClass.baseClass == nil {
            this.errorAt(call, "S0094", "super(...) 只能出现在有父类的类构造中")
            return this.context.types.voidType()
        }
        var base_class = this.context.currentClass.baseClass
        var constructor = base_class.findConstructor()
        var argument_types = this.checkArgumentExpressions(call.arguments)
        if constructor != nil {
            this.refineLambdaArguments(constructor.symbol, call.arguments, argument_types)
            this.checkArgumentsAgainst(constructor.symbol, argument_types, call)
        }
        return this.context.types.voidType()
    }

    /* 实参只求值一次：先得到类型列表，后面按候选打分复用。 */
    checkArgumentExpressions(arguments: Vector<ArgumentNode>): Vector<TypeInfo> {
        var argument_types: Vector<TypeInfo> = []
        for argument in arguments {
            /* 命名实参：当前按位置匹配（名字仅保留在语法树里） */
            var saved_allow = this.expressions.lambdaAllowed
            this.expressions.lambdaAllowed = true
            argument_types.push(this.expressions.checkExpression(argument.value, nil))
            this.expressions.lambdaAllowed = saved_allow
            /* 多返回值不是一等值：不能直接当实参 */
            if argument.value is CallExpr {
                var argument_call = argument.value as CallExpr
                var argument_symbol = this.context.nodeSymbol(argument_call.callee.nodeId)
                if argument_symbol != nil && argument_symbol.type != nil &&
                   argument_symbol.type.isMultiReturn() {
                    this.errorAt(argument.value, "S0090", "多返回值不能作为实参传递")
                }
            }
        }
        return argument_types
    }

    /* 选中候选后，用候选形参类型细化 lambda 实参（参数自动推导 + 返回类型重算）。
     * 泛型候选先用其它实参推导类型参数映射，再替换形参里的类型参数。 */
    refineLambdaArguments(candidate: Symbol, arguments: Vector<ArgumentNode>,
                          argument_types: Vector<TypeInfo>) {
        if candidate == nil {
            return
        }
        var parameter_types = candidate.parameterTypes()
        if this.isGenericSymbol(candidate) {
            var mapping: Map<string, TypeInfo> = new Map<string, TypeInfo>()
            var mapping_index = 0
            while mapping_index < parameter_types.length &&
                  mapping_index < argument_types.length {
                this.unifyTypeParameters(parameter_types[mapping_index],
                                         argument_types[mapping_index], mapping)
                mapping_index += 1
            }
            var substituted: Vector<TypeInfo> = []
            for parameter_type in parameter_types {
                substituted.push(this.substituteTypeParameters(parameter_type, mapping))
            }
            parameter_types = substituted
        }
        this.refineLambdaByTypes(arguments, parameter_types)
    }

    refineLambdaByType(function_type: TypeInfo, arguments: Vector<ArgumentNode>) {
        if function_type == nil || !function_type.isFunction() {
            return
        }
        this.refineLambdaByTypes(arguments, function_type.parameterTypes)
    }

    refineLambdaByTypes(arguments: Vector<ArgumentNode>, parameter_types: Vector<TypeInfo>) {
        var index = 0
        while index < arguments.length {
            var argument = arguments[index]
            if argument.value is LambdaExpr && index < parameter_types.length {
                this.expressions.refineLambda(argument.value as LambdaExpr,
                                              parameter_types[index])
            }
            index += 1
        }
    }

    checkIdentifierCall(call: CallExpr, callee: IdentifierExpr): TypeInfo {
        var name = callee.name
        /* 1) 局部闭包变量 */
        var symbol = this.context.lookupSymbol(name)
        if symbol != nil && symbol.type != nil && symbol.type.isFunction() &&
           symbol.kind != SymbolKind.SkFunction {
            var argument_types = this.checkArgumentExpressions(call.arguments)
            this.refineLambdaByType(symbol.type, call.arguments)
            this.checkArgumentTypes(symbol.type, argument_types, call)
            this.context.setNodeSymbol(callee.nodeId, symbol)
            if symbol.type.returnType != nil {
                return symbol.type.returnType
            }
            return this.context.types.voidType()
        }
        /* 2) 类名 → 构造 */
        var class_info = this.findClassByName(name, callee)
        if class_info != nil && !class_info.isEnum() {
            var empty: Map<string, TypeInfo> = this.context.typeParameters
            var object_type = this.context.types.classType(class_info, [])
            if class_info.name == "String" {
                object_type = this.context.types.stringType()
            }
            var constructor = class_info.findConstructor()
            var constructor_arguments = this.checkArgumentExpressions(call.arguments)
            if constructor != nil {
                this.refineLambdaArguments(constructor.symbol, call.arguments,
                                           constructor_arguments)
                this.checkArgumentsAgainst(constructor.symbol, constructor_arguments, call)
            } else if constructor_arguments.length > 0 {
                this.errorAt(call, "S0062", "类 '" + class_info.name + "' 没有构造函数")
            }
            this.context.setNodeClass(callee.nodeId, class_info)
            return object_type
        }
        /* 3) 全局函数组（含 runtime 豁免） */
        var function_symbol = this.findGlobalFunction(name)
        if function_symbol != nil {
            var function_arguments = this.checkArgumentExpressions(call.arguments)
            var chosen = this.resolveOverload(function_symbol, function_arguments, call)
            if chosen != nil {
                this.context.setNodeSymbol(callee.nodeId, chosen)
                this.checkAccess(chosen, callee)
                this.refineLambdaArguments(chosen, call.arguments, function_arguments)
                var inferred_type = this.inferGenericReturnType(chosen, function_arguments)
                if inferred_type != nil {
                    return inferred_type
                }
                if chosen.type != nil && chosen.type.returnType != nil {
                    return chosen.type.returnType
                }
            }
            return this.context.types.voidType()
        }
        /* 旧编译器注入的运行时内建（rt_sys_call / rt_mem_* 等）：y2 不生成
         * 这些函数，语义层按 int 返回值宽松接受，避免平台库阻塞检查。 */
        if name.startsWith("rt_") {
            this.checkArgumentExpressions(call.arguments)
            return this.intType()
        }
        this.errorAt(callee, "S0065", "未定义的函数 '" + name + "'")
        return this.anyType()
    }

    checkMemberCall(call: CallExpr, callee: MemberExpr): TypeInfo {
        /* A) 模块.函数：模块必须先在当前文件 import（不再隐式推断模块名） */
        if callee.receiver is IdentifierExpr {
            var module_name = (callee.receiver as IdentifierExpr).name
            var imported_package = ""
            if !this.isShadowedName(module_name) {
                imported_package = this.context.lookupImport(this.context.currentSource, module_name)
            }
            if imported_package.length > 0 {
                var qualified = qualify_name(imported_package, callee.memberName)
                if this.context.globalFunctions.has(qualified) {
                    var module_function = this.context.globalFunctions[qualified]
                    this.context.reportCrossPackageExport(module_function.isExported,
                                                          module_function.packageName,
                                                          module_function.name,
                                                          this.context.currentSource, callee)
                    var module_arguments = this.checkArgumentExpressions(call.arguments)
                    var module_chosen = this.resolveOverload(module_function, module_arguments, call)
                    if module_chosen != nil {
                        this.context.setNodeSymbol(callee.nodeId, module_chosen)
                        this.checkAccess(module_chosen, callee)
                        this.refineLambdaArguments(module_chosen, call.arguments,
                                                   module_arguments)
                        var module_inferred = this.inferGenericReturnType(module_chosen,
                                                                         module_arguments)
                        if module_inferred != nil {
                            return module_inferred
                        }
                        if module_chosen.type != nil && module_chosen.type.returnType != nil {
                            return module_chosen.type.returnType
                        }
                    }
                    return this.context.types.voidType()
                }
                /* 模块.类(...)：按构造处理 */
                if this.context.classMap.has(qualified) {
                    var module_class = this.context.classMap[qualified]
                    this.context.reportCrossPackageExport(module_class.isExported,
                                                          module_class.packageName,
                                                          module_class.name,
                                                          this.context.currentSource, callee)
                    var module_class_arguments = this.checkArgumentExpressions(call.arguments)
                    var module_constructor = module_class.findConstructor()
                    if module_constructor != nil {
                        this.refineLambdaArguments(module_constructor.symbol, call.arguments,
                                                   module_class_arguments)
                        this.checkArgumentsAgainst(module_constructor.symbol, module_class_arguments, call)
                    }
                    this.context.setNodeClass(callee.nodeId, module_class)
                    return this.classTypeOf(module_class)
                }
            }
        }
        /* B) 类名.静态方法：接收者是类名（String.fromCString / Point.origin） */
        if callee.receiver is IdentifierExpr {
            var static_receiver_name = (callee.receiver as IdentifierExpr).name
            var static_receiver_class = this.findClassByName(static_receiver_name, callee.receiver)
            if static_receiver_class != nil {
                this.context.setNodeStaticClass(callee.receiver.nodeId, static_receiver_class)
                return this.checkStaticMethodCall(call, callee, static_receiver_class)
            }
        }
        /* D) 实例方法：先检查接收者表达式（同时可能得到"类引用"节点）。
         * 顺序很重要：模块.类.静态方法 需要接收者先被检查过才写得出 nodeClass。 */
        var receiver_type = this.expressions.checkExpression(callee.receiver, nil)
        var static_class = this.context.nodeStaticClass(callee.receiver.nodeId)
        if static_class != nil {
            /* C) 接收者表达式本身就是"类引用"（模块.类.静态方法） */
            return this.checkStaticMethodCall(call, callee, static_class)
        }
        var owner_class = receiver_type.classInfo
        if receiver_type.isStringType() {
            owner_class = this.context.findClass("String")
        }
        /* 原生数组复用 Array<T> 类的方法（join/slice/contains 等） */
        if receiver_type.isNativeArray() {
            owner_class = this.context.findClass("Array")
        }
        if owner_class == nil {
            /* any / 类型参数：动态派发，返回 any */
            if receiver_type.isAny() || receiver_type.isTypeParameter() {
                this.checkArgumentExpressions(call.arguments)
                return this.anyType()
            }
            this.errorAt(callee, "S0067", "类型 '" + receiver_type.name + "' 没有方法 '" +
                         callee.memberName + "'")
            return this.anyType()
        }
        var methods = owner_class.findMethods(callee.memberName)
        if methods.length == 0 {
            this.errorAt(callee, "S0068", "类型 '" + owner_class.name + "' 没有方法 '" +
                         callee.memberName + "'")
            return this.anyType()
        }
        var method_arguments = this.checkArgumentExpressions(call.arguments)
        var best: MethodInfo = nil
        var best_score = -100000
        var index = 0
        while index < methods.length {
            if !methods[index].isStatic {
                var score = this.scoreCandidate(methods[index].symbol, method_arguments)
                if score > best_score {
                    best_score = score
                    best = methods[index]
                }
            }
            index += 1
        }
        if best == nil || best_score < 0 {
            this.errorAt(call, "S0069", "方法 '" + callee.memberName + "' 没有匹配的实参组合")
            return this.anyType()
        }
        this.context.setNodeSymbol(callee.nodeId, best.symbol)
        this.checkAccess(best.symbol, callee)
        this.refineLambdaArguments(best.symbol, call.arguments, method_arguments)
        if best.symbol.type != nil && best.symbol.type.returnType != nil {
            return this.bindReceiverTypeArguments(receiver_type, best.symbol.type.returnType)
        }
        return this.context.types.voidType()
    }

    /* 泛型类实例方法的返回类型里可能出现类的类型参数（Map<K, V> 的 get 返回 V、
     * keys 返回 Vector<K>）。用接收者的类型实参替换它（Map<string, int>.keys →
     * Vector<string>、values → Vector<int>），否则调用点拿到的是未绑定的类型参数，
     * "整数值当字符串"之类的转换会被静默跳过。 */
    bindReceiverTypeArguments(receiver_type: TypeInfo, return_type: TypeInfo): TypeInfo {
        if receiver_type == nil || return_type == nil {
            return return_type
        }
        if !receiver_type.isClassType() || receiver_type.classInfo == nil {
            return return_type
        }
        var names = receiver_type.classInfo.typeParameters
        if names.length == 0 || receiver_type.typeArguments.length == 0 {
            return return_type
        }
        var mapping: Map<string, TypeInfo> = new Map<string, TypeInfo>()
        var index = 0
        while index < names.length && index < receiver_type.typeArguments.length {
            mapping.set(names[index], receiver_type.typeArguments[index])
            index += 1
        }
        return this.substituteTypeParameters(return_type, mapping)
    }

    /* 泛型自由函数（function gmap<T, U>(...)）的返回类型：
     * 签名里的返回类型在解析阶段被擦成 any，这里按实参类型推导类型实参，
     * 再把声明里的返回类型（nodeType(returnType) 保留了 Vector<U> 的写法）
     * 替换成具体类型（gmap(xs, f) → Vector<int>）。推导不全时返回 nil，
     * 调用方回退到擦除后的 any。 */
    inferGenericReturnType(chosen: Symbol, argument_types: Vector<TypeInfo>): TypeInfo {
        if chosen == nil || chosen.type == nil {
            return nil
        }
        var declaration = chosen.declaration
        if declaration == nil || !(declaration is FunctionDeclNode) {
            return nil
        }
        var function_decl = declaration as FunctionDeclNode
        if function_decl.typeParameters.length == 0 || function_decl.returnType == nil {
            return nil
        }
        var declared_return = this.context.nodeType(function_decl.returnType.nodeId)
        if declared_return == nil {
            return nil
        }
        var mapping: Map<string, TypeInfo> = new Map<string, TypeInfo>()
        var parameter_types = chosen.type.parameterTypes
        var index = 0
        while index < parameter_types.length && index < argument_types.length {
            this.unifyTypeParameters(parameter_types[index], argument_types[index], mapping)
            index += 1
        }
        for parameter in function_decl.typeParameters {
            if !mapping.has(parameter.name) {
                return nil
            }
        }
        return this.substituteTypeParameters(declared_return, mapping)
    }

    /* 形参类型 × 实参类型 → 类型参数绑定（递归进类实参 / 指针 / 数组 / 函数签名） */
    unifyTypeParameters(parameter: TypeInfo, argument: TypeInfo,
                        mapping: Map<string, TypeInfo>) {
        if parameter == nil || argument == nil {
            return
        }
        if parameter.isTypeParameter() {
            if !mapping.has(parameter.name) {
                mapping.set(parameter.name, argument)
            }
            return
        }
        if parameter.isClassType() && argument.isClassType() &&
           parameter.typeArguments.length > 0 &&
           parameter.typeArguments.length == argument.typeArguments.length {
            var index = 0
            while index < parameter.typeArguments.length {
                this.unifyTypeParameters(parameter.typeArguments[index],
                                         argument.typeArguments[index], mapping)
                index += 1
            }
            return
        }
        if parameter.isFunction() && argument.isFunction() {
            var parameter_count = parameter.parameterTypes.length
            if parameter_count == argument.parameterTypes.length {
                var position = 0
                while position < parameter_count {
                    this.unifyTypeParameters(parameter.parameterTypes[position],
                                             argument.parameterTypes[position], mapping)
                    position += 1
                }
            }
            this.unifyTypeParameters(parameter.returnType, argument.returnType, mapping)
            return
        }
        if parameter.isPointer() && argument.isPointer() {
            this.unifyTypeParameters(parameter.elementType, argument.elementType, mapping)
            return
        }
        if parameter.isNativeArray() && argument.isNativeArray() {
            this.unifyTypeParameters(parameter.elementType, argument.elementType, mapping)
        }
    }

    /* 递归替换类型里的类型参数（返回新类型对象，不改动共享的方法签名类型） */
    substituteTypeParameters(type_info: TypeInfo, mapping: Map<string, TypeInfo>): TypeInfo {
        if type_info == nil {
            return nil
        }
        if type_info.isTypeParameter() {
            if mapping.has(type_info.name) {
                return mapping[type_info.name]
            }
            return type_info
        }
        if type_info.isClassType() && type_info.typeArguments.length > 0 {
            var replaced: Vector<TypeInfo> = []
            for argument in type_info.typeArguments {
                replaced.push(this.substituteTypeParameters(argument, mapping))
            }
            return this.context.types.classType(type_info.classInfo, replaced)
        }
        if type_info.isPointer() && type_info.elementType != nil {
            var pointee = this.substituteTypeParameters(type_info.elementType, mapping)
            if pointee == type_info.elementType {
                return type_info
            }
            return this.context.types.pointerType(pointee)
        }
        if type_info.isNativeArray() && type_info.elementType != nil {
            var element = this.substituteTypeParameters(type_info.elementType, mapping)
            if element == type_info.elementType {
                return type_info
            }
            return this.context.types.nativeArrayType(element, type_info.fixedLength)
        }
        return type_info
    }

    moduleHasMember(package_name: string, member_name: string): bool {
        var qualified = qualify_name(package_name, member_name)
        if this.context.globalFunctions.has(qualified) {
            return true
        }
        if this.context.globalVariables.has(qualified) {
            return true
        }
        if this.context.classMap.has(qualified) {
            return true
        }
        return false
    }

    /* 静态方法调用：按实参挑重载。 */
    checkStaticMethodCall(call: CallExpr, callee: MemberExpr, owner_class: ClassInfo): TypeInfo {
        var static_methods = owner_class.findMethods(callee.memberName)
        var static_arguments = this.checkArgumentExpressions(call.arguments)
        var best: MethodInfo = nil
        var best_score = -100000
        var index = 0
        while index < static_methods.length {
            if static_methods[index].isStatic {
                var score = this.scoreCandidate(static_methods[index].symbol, static_arguments)
                if score > best_score {
                    best_score = score
                    best = static_methods[index]
                }
            }
            index += 1
        }
        if best == nil || best_score < 0 {
            this.errorAt(callee, "S0066", "类型 '" + owner_class.name + "' 没有匹配的静态方法 '" +
                         callee.memberName + "'")
            return this.context.types.voidType()
        }
        this.context.setNodeSymbol(callee.nodeId, best.symbol)
        this.checkAccess(best.symbol, callee)
        this.refineLambdaArguments(best.symbol, call.arguments, static_arguments)
        if best.symbol.type != nil && best.symbol.type.returnType != nil {
            return best.symbol.type.returnType
        }
        return this.context.types.voidType()
    }

    findGlobalFunction(name: string): Symbol {
        var qualified = qualify_name(this.context.currentPackage, name)
        if this.context.globalFunctions.has(qualified) {
            return this.context.globalFunctions[qualified]
        }
        /* 分组导入的函数别名（import "pkg" { open as openFile }）：
         * 别名符号已经按文件登记在作用域里，直接命中即可。 */
        var scoped = this.context.lookupSymbol(name)
        if scoped != nil && scoped.isFunction() {
            return scoped
        }
        var runtime_qualified = qualify_name("runtime", name)
        if this.context.globalFunctions.has(runtime_qualified) {
            return this.context.globalFunctions[runtime_qualified]
        }
        return nil
    }

    /* ---------------------------------------------------------------- 重载 */

    resolveOverload(function_symbol: Symbol, argument_types: Vector<TypeInfo>, node: AstNode): Symbol {
        /* 带命名实参时按名字定位形参，不能再按实参个数筛候选 */
        var has_named = false
        var call = node
        if call != nil && call is CallExpr {
            for argument in (call as CallExpr).arguments {
                if argument.name.length > 0 {
                    has_named = true
                }
            }
        }
        var candidates = function_symbol.candidatesWithArity(argument_types.length)
        if has_named {
            candidates = []
            for overload in function_symbol.overloads {
                candidates.push(overload)
            }
            if candidates.length == 0 {
                candidates.push(function_symbol)
            }
        }
        if candidates.length == 0 && function_symbol.overloads.length == 0 {
            candidates.push(function_symbol)
        }
        var best: Symbol = nil
        var best_score = -100000
        for candidate in candidates {
            var score = -1
            if has_named {
                score = this.scoreNamedCandidate(candidate, call as CallExpr, argument_types)
            } else {
                score = this.scoreCandidate(candidate, argument_types)
            }
            if score > best_score {
                best_score = score
                best = candidate
            }
        }
        if best == nil || best_score < 0 {
            this.errorAt(node, "S0070", "函数 '" + function_symbol.name + "' 没有匹配的实参组合")
            return nil
        }
        return best
    }

    /* 命名实参的候选打分：命名实参按形参名定位，位置实参依次填未占用的位置。
     * 缺省位置必须都有默认值。 */
    scoreNamedCandidate(candidate: Symbol, call: CallExpr, argument_types: Vector<TypeInfo>): int {
        var declaration = candidate.declaration
        if declaration == nil || !(declaration is FunctionDeclNode) {
            return this.scoreCandidate(candidate, argument_types)
        }
        var parameters = (declaration as FunctionDeclNode).parameters
        var parameter_types = candidate.parameterTypes()
        var used: Map<int, bool> = new Map<int, bool>()
        var score = 0
        var positional = 0
        var index = 0
        while index < call.arguments.length {
            var argument = call.arguments[index]
            var target = -1
            if argument.name.length > 0 {
                var probe = 0
                while probe < parameters.length {
                    if parameters[probe].name == argument.name {
                        target = probe
                    }
                    probe += 1
                }
                if target < 0 {
                    return -1
                }
            } else {
                while positional < parameters.length && used.has(positional) {
                    positional += 1
                }
                if positional >= parameters.length {
                    return -1
                }
                target = positional
                positional += 1
            }
            if used.has(target) {
                return -1
            }
            used.set(target, true)
            var parameter_type: TypeInfo = nil
            if target < parameter_types.length {
                parameter_type = parameter_types[target]
            }
            var argument_type = argument_types[index]
            if parameter_type == nil || argument_type == nil {
                score += 1
            } else if parameter_type.sameAs(argument_type) {
                score += 3
            } else if parameter_type.isAssignableFrom(argument_type) {
                score += 2
            } else if this.isGenericSymbol(candidate) {
                score += 1
            } else {
                return -1
            }
            index += 1
        }
        /* 未被填充的形参必须有默认值（可变参数允许为空） */
        var missing = 0
        while missing < parameters.length {
            if !used.has(missing) {
                if candidate.isVariadic && missing == parameters.length - 1 {
                    missing += 1
                    continue
                }
                if !this.hasDefaultValue(candidate, missing) {
                    return -1
                }
            }
            missing += 1
        }
        return score
    }

    /* 候选打分：精确匹配 3 分，可赋值 2 分，无类型标注 1 分；不匹配返回 -1。
     * 实参个数不足但有默认值仍可接受（少一分）。 */
    scoreCandidate(candidate: Symbol, argument_types: Vector<TypeInfo>): int {
        /* 泛型函数/方法：类型参数由调用点推断（单态化在代码生成阶段），
         * 这里只校验个数，不做严格类型匹配。 */
        if this.isGenericSymbol(candidate) {
            return 1
        }
        var parameter_types = candidate.parameterTypes()
        var score = 0
        var index = 0
        while index < argument_types.length {
            var parameter_type: TypeInfo = nil
            if index < parameter_types.length {
                parameter_type = parameter_types[index]
            } else if candidate.isVariadic && parameter_types.length > 0 {
                parameter_type = parameter_types[parameter_types.length - 1]
            } else {
                return -1
            }
            if parameter_type == nil {
                score += 1
            } else if parameter_type.sameAs(argument_types[index]) {
                score += 3
            } else if parameter_type.isAssignableFrom(argument_types[index]) {
                score += 2
            } else if candidate.isVariadic && index >= parameter_types.length - 1 &&
                      parameter_type.isStringType() {
                /* 可变 string 形参（print / println 等）：任意值可隐式转字符串 */
                score += 1
            } else {
                return -1
            }
            index += 1
        }
        /* 实参过少：剩余参数必须有默认值；可变形参本身允许 0 个 */
        if argument_types.length < parameter_types.length {
            var missing = index
            while missing < parameter_types.length {
                if candidate.isVariadic && missing == parameter_types.length - 1 {
                    missing += 1
                    continue
                }
                if !this.hasDefaultValue(candidate, missing) {
                    return -1
                }
                missing += 1
            }
        }
        return score
    }

    isGenericSymbol(candidate: Symbol): bool {
        var declaration = candidate.declaration
        if declaration == nil {
            return false
        }
        if declaration is FunctionDeclNode {
            var function_decl = declaration as FunctionDeclNode
            return function_decl.typeParameters.length > 0
        }
        return false
    }

    hasDefaultValue(candidate: Symbol, parameter_index: int): bool {
        var declaration = candidate.declaration
        if declaration == nil {
            return false
        }
        /* MethodDeclNode 继承自 FunctionDeclNode，方法默认参数同样适用 */
        if declaration is FunctionDeclNode {
            var function_decl = declaration as FunctionDeclNode
            if parameter_index < function_decl.parameters.length {
                return function_decl.parameters[parameter_index].defaultValue != nil
            }
        }
        return false
    }

    checkArgumentsAgainst(candidate: Symbol, argument_types: Vector<TypeInfo>, node: AstNode) {
        if this.scoreCandidate(candidate, argument_types) < 0 {
            this.errorAt(node, "S0071", "实参与 '" + candidate.name + "' 的形参不匹配")
        }
    }

    checkArgumentTypes(function_type: TypeInfo, argument_types: Vector<TypeInfo>, node: AstNode) {
        var parameter_types = function_type.parameterTypes
        if argument_types.length != parameter_types.length {
            this.errorAt(node, "S0072", "调用需要 " + (string)parameter_types.length +
                         " 个实参，实际 " + (string)argument_types.length + " 个")
            return
        }
        var index = 0
        while index < argument_types.length {
            var parameter_type = parameter_types[index]
            if parameter_type != nil && !parameter_type.isAssignableFrom(argument_types[index]) {
                this.errorAt(node, "S0073", "第 " + (string)(index + 1) + " 个实参类型 '" +
                             argument_types[index].name + "' 不能赋给 '" + parameter_type.name + "'")
            }
            index += 1
        }
    }
}
