// ============================================================================
// compiler / semantic —— 类型解析（第二遍）
//
// 把语法层的 TypeRefNode 解析成规范化的 TypeInfo：
//   * 基本类型、string/any/void/nil
//   * 类 / 结构体 / 接口 / 枚举（支持 "包.类" 限定名）
//   * 泛型实例 Vector<int>、Map<string, Node>
//   * 指针 Ptr<T>、原生数组 T[] / T[N]、函数类型
//   * 类型参数（类的 T、方法的 T、where 约束）
//   * 别名（可递归，带循环检测）
//
// 解析结果同时写入 context.nodeTypes（按 TypeRefNode.nodeId），
// 这样语句检查器与代码生成不需要重复解析同一个类型。
// ============================================================================

import "frontend" { AliasDeclNode, ArrayTypeRef, AstNode, ClassDeclNode, FieldDeclNode, FunctionDeclNode, FunctionTypeRef, GlobalVarDeclNode, InterfaceDeclNode, InterfaceMethodNode, MethodDeclNode, NamedTypeRef, PointerTypeRef, TypeRefNode }

export class TypeResolver {
    var context: SemanticContext
    var aliasTypes: Map<string, TypeInfo> = new Map<string, TypeInfo>()
    var aliasInProgress: Map<string, bool> = new Map<string, bool>()

    init(context: SemanticContext) {
        this.context = context
        this.aliasTypes = new Map<string, TypeInfo>()
        this.aliasInProgress = new Map<string, bool>()
    }

    resolveAll() {
        this.resolveInheritance()
        this.resolveAliases()
        this.resolveClassMembers()
        this.resolveFunctions()
        this.resolveGlobals()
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

    /* ---------------------------------------------------------------- 继承 */

    resolveInheritance() {
        for class_info in this.context.allClasses {
            var declaration = class_info.declaration
            this.context.currentSource = class_info.sourcePath
            if declaration is ClassDeclNode {
                var class_decl = declaration as ClassDeclNode
                if class_decl.baseTypeName.length > 0 {
                    var base_info = this.findClassByName(class_decl.baseTypeName, class_info.packageName)
                    if base_info == nil {
                        this.errorAt(class_decl, "S0010", "未找到父类 '" + class_decl.baseTypeName + "'")
                    } else if base_info.qualifiedName == class_info.qualifiedName {
                        this.errorAt(class_decl, "S0011", "类不能继承自身 '" + class_decl.name + "'")
                    } else {
                        this.checkClassExport(base_info, class_decl)
                        class_info.baseClass = base_info
                    }
                } else if class_info.name != "Object" {
                    /* 未写显式父类时隐式继承 Object（提供 typeName/toString/equals） */
                    class_info.baseClass = this.findClassByName("Object", "runtime")
                }
                for interface_name in class_decl.interfaceNames {
                    var interface_info = this.findClassByName(interface_name, class_info.packageName)
                    if interface_info == nil {
                        this.errorAt(class_decl, "S0012", "未找到接口 '" + interface_name + "'")
                    } else if !interface_info.isInterface() {
                        this.errorAt(class_decl, "S0013", "'" + interface_name + "' 不是接口")
                    } else {
                        this.checkClassExport(interface_info, class_decl)
                        class_info.interfaces.push(interface_info)
                    }
                }
                continue
            }
            if declaration is InterfaceDeclNode {
                var interface_decl = declaration as InterfaceDeclNode
                for base_name in interface_decl.baseInterfaceNames {
                    var parent_interface = this.findClassByName(base_name, class_info.packageName)
                    if parent_interface == nil {
                        this.errorAt(interface_decl, "S0012", "未找到父接口 '" + base_name + "'")
                    } else if !parent_interface.isInterface() {
                        this.errorAt(interface_decl, "S0013", "'" + base_name + "' 不是接口")
                    } else {
                        this.checkClassExport(parent_interface, interface_decl)
                        class_info.interfaces.push(parent_interface)
                    }
                }
            }
        }
    }

    /* ---------------------------------------------------------------- 别名 */

    resolveAliases() {
        for declaration in this.context.aliasDeclarations {
            var package_name = package_of_path(declaration.location.file_path)
            this.context.currentSource = declaration.location.file_path
            var type_info = this.resolveAliasDeclaration(declaration, package_name)
            var qualified = qualify_name(package_name, declaration.name)
            this.aliasTypes.set(qualified, type_info)
            /* 同时登记为符号，便于"别名出现在值位置"时给出明确诊断 */
            var symbol = new Symbol(declaration.name, SymbolKind.SkAlias)
            symbol.declaration = declaration
            symbol.type = type_info
            symbol.qualifiedName = qualified
            symbol.packageName = package_name
            symbol.sourcePath = declaration.location.file_path
            this.context.packageScope(package_name).define(symbol)
        }
    }

    resolveAliasDeclaration(declaration: AliasDeclNode, package_name: string): TypeInfo {
        var qualified = qualify_name(package_name, declaration.name)
        if this.aliasTypes.has(qualified) {
            return this.aliasTypes[qualified]
        }
        if this.aliasInProgress.has(qualified) {
            this.errorAt(declaration, "S0014", "类型别名存在循环引用 '" + declaration.name + "'")
            return this.context.types.anyType()
        }
        this.aliasInProgress.set(qualified, true)
        var empty: Map<string, TypeInfo> = new Map<string, TypeInfo>()
        var type_info = this.resolveTypeRef(declaration.targetType, empty)
        this.aliasInProgress.set(qualified, false)
        return type_info
    }

    findAlias(name: string, package_name: string): TypeInfo {
        var qualified = qualify_name(package_name, name)
        if this.aliasTypes.has(qualified) {
            return this.aliasTypes[qualified]
        }
        return nil
    }

    /* ---------------------------------------------------------------- 类型引用 */

    resolveTypeRef(type_ref: TypeRefNode, type_parameters: Map<string, TypeInfo>): TypeInfo {
        if type_ref == nil {
            return this.context.types.voidType()
        }
        var result = this.resolveTypeRefInner(type_ref, type_parameters)
        /* 每个类型引用节点都记录解析结果，供语句检查与代码生成直接读取 */
        this.context.setNodeType(type_ref.nodeId, result)
        return result
    }

    resolveTypeRefInner(type_ref: TypeRefNode, type_parameters: Map<string, TypeInfo>): TypeInfo {
        if type_ref is PointerTypeRef {
            var pointer_ref = type_ref as PointerTypeRef
            var element = this.resolveTypeRef(pointer_ref.elementType, type_parameters)
            return this.context.types.pointerType(element)
        }
        if type_ref is ArrayTypeRef {
            var array_ref = type_ref as ArrayTypeRef
            var element_type = this.resolveTypeRef(array_ref.elementType, type_parameters)
            return this.context.types.nativeArrayType(element_type, array_ref.fixedLength)
        }
        if type_ref is FunctionTypeRef {
            var function_ref = type_ref as FunctionTypeRef
            var parameter_types: Vector<TypeInfo> = []
            for parameter_ref in function_ref.parameterTypes {
                parameter_types.push(this.resolveTypeRef(parameter_ref, type_parameters))
            }
            var result_type = this.context.types.voidType()
            if function_ref.returnType != nil {
                result_type = this.resolveTypeRef(function_ref.returnType, type_parameters)
            }
            return this.context.types.functionType(parameter_types, result_type)
        }
        var named = type_ref as NamedTypeRef
        return this.resolveNamedType(named, type_parameters)
    }

    resolveNamedType(named: NamedTypeRef, type_parameters: Map<string, TypeInfo>): TypeInfo {
        var name = named.name
        /* 1) 类型参数优先（T 可能遮蔽同名类） */
        if type_parameters != nil && type_parameters.has(name) {
            return type_parameters[name]
        }
        /* 2) 基本类型（void 已从语言删除：无返回值就不写返回类型） */
        if name == "nil" {
            return this.context.types.nilType()
        }
        if name == "any" || name == "Object" || name == "bytes" {
            return this.context.types.anyType()
        }
        if name == "string" || name == "String" {
            return this.context.types.stringType()
        }
        var primitive = this.context.types.primitive(name)
        if primitive != nil {
            return primitive
        }
        /* Ptr<T> 与 &T 等价：写成 NamedTypeRef 时在这里归一到指针类型 */
        if name == "Ptr" {
            var pointer_arguments: Vector<TypeInfo> = []
            for argument_ref in named.typeArguments {
                pointer_arguments.push(this.resolveTypeRef(argument_ref, type_parameters))
            }
            if pointer_arguments.length == 1 {
                return this.context.types.pointerType(pointer_arguments[0])
            }
            return this.context.types.pointerType(this.context.types.voidType())
        }
        /* 3) 别名 */
        var package_name = this.context.currentPackage
        var alias_type = this.findAlias(name, package_name)
        if alias_type != nil {
            return alias_type
        }
        /* 4) 类 / 接口 / 枚举（同包 / runtime 自动并入 / import 后的模块限定名） */
        var class_info = this.findClassByName(name, package_name)
        if class_info == nil {
            this.errorAt(named, "S0015", "未找到类型 '" + name + "'")
            return this.context.types.anyType()
        }
        this.checkClassExport(class_info, named)
        /* 枚举在运行期就是 int：类型位置与值位置统一按 int 处理 */
        if class_info.isEnum() {
            return this.context.types.primitive("int")
        }
        /* 5) 泛型实参 */
        var type_arguments: Vector<TypeInfo> = []
        for argument_ref in named.typeArguments {
            type_arguments.push(this.resolveTypeRef(argument_ref, type_parameters))
        }
        if class_info.typeParameters.length != type_arguments.length {
            if type_arguments.length > 0 {
                this.errorAt(named, "S0016", "类型 '" + name + "' 需要 " +
                             (string)class_info.typeParameters.length + " 个类型实参，实际 " +
                             (string)type_arguments.length + " 个")
            }
            /* 未写实参时按擦除处理：全部补 any */
            while type_arguments.length < class_info.typeParameters.length {
                type_arguments.push(this.context.types.anyType())
            }
        }
        var type_info = this.context.types.classType(class_info, type_arguments)
        return type_info
    }

    /* 类名查找：严格走模块规则（不再按全局唯一短名跨包兜底）。 */
    findClassByName(name: string, package_name: string): ClassInfo {
        return this.context.lookupClass(name, package_name, this.context.currentSource)
    }

    checkClassExport(class_info: ClassInfo, node: AstNode) {
        if class_info == nil {
            return
        }
        this.context.reportCrossPackageExport(class_info.isExported, class_info.packageName,
                                              class_info.name, this.context.currentSource, node)
    }

    /* ---------------------------------------------------------------- 类成员 */

    resolveClassMembers() {
        for class_info in this.context.allClasses {
            this.context.currentSource = class_info.sourcePath
            this.context.currentPackage = class_info.packageName
            var class_type_parameters = this.typeParametersOf(class_info.typeParameters)
            var declaration = class_info.declaration
            if declaration is ClassDeclNode {
                this.resolveFieldTypes(class_info, class_type_parameters)
                for method_info in class_info.methods {
                    this.resolveMethodSignature(method_info, class_info, class_type_parameters)
                }
                continue
            }
            if declaration is InterfaceDeclNode {
                for method_info in class_info.interfaceMethods {
                    this.resolveInterfaceSignature(method_info, class_info)
                }
            }
        }
    }

    typeParametersOf(names: Vector<string>): Map<string, TypeInfo> {
        var type_parameters: Map<string, TypeInfo> = new Map<string, TypeInfo>()
        for name in names {
            type_parameters.set(name, this.context.types.typeParameterType(name))
        }
        return type_parameters
    }

    resolveFieldTypes(class_info: ClassInfo, class_type_parameters: Map<string, TypeInfo>) {
        for field_info in class_info.fields {
            var field_decl = field_info.declaration
            if field_decl is FieldDeclNode {
                var typed_field = field_decl as FieldDeclNode
                if typed_field.declaredType != nil {
                    field_info.type = this.resolveTypeRef(typed_field.declaredType, class_type_parameters)
                    this.context.setNodeType(typed_field.declaredType.nodeId, field_info.type)
                } else if typed_field.initializer != nil {
                    /* 无类型标注：初始值类型由表达式检查器推断（先占位 any） */
                    field_info.type = this.context.types.anyType()
                } else {
                    this.errorAt(typed_field, "S0017", "字段 '" + field_info.name + "' 缺少类型或初始值")
                    field_info.type = this.context.types.anyType()
                }
                /* 同步到字段符号，成员访问直接读符号类型 */
                if field_info.symbol != nil {
                    field_info.symbol.type = field_info.type
                }
            }
        }
    }

    resolveMethodSignature(method_info: MethodInfo, class_info: ClassInfo,
                           class_type_parameters: Map<string, TypeInfo>) {
        var method_decl = method_info.declaration
        if method_decl == nil {
            return
        }
        if !(method_decl is MethodDeclNode) {
            return
        }
        var typed_method = method_decl as MethodDeclNode
        var type_parameters = this.copyTypeParameters(class_type_parameters)
        for parameter in typed_method.typeParameters {
            type_parameters.set(parameter.name, this.context.types.typeParameterType(parameter.name))
        }
        var parameter_types: Vector<TypeInfo> = []
        for parameter in typed_method.parameters {
            if parameter.declaredType != nil {
                var parameter_type = this.resolveTypeRef(parameter.declaredType, type_parameters)
                parameter_types.push(parameter_type)
                this.context.setNodeType(parameter.nodeId, parameter_type)
            } else {
                parameter_types.push(nil)
            }
        }
        var return_type = this.context.types.voidType()
        if typed_method.returnType != nil {
            return_type = this.resolveTypeRef(typed_method.returnType, type_parameters)
            this.context.setNodeType(typed_method.returnType.nodeId, return_type)
        }
        /* 泛型方法：类型参数未单态化前，返回值按 any 处理（避免把 Vector<U> 当具体类型） */
        if typed_method.typeParameters.length > 0 {
            return_type = this.context.types.anyType()
        }
        method_info.symbol.type = this.context.types.functionType(parameter_types, return_type)
    }

    resolveInterfaceSignature(method_info: MethodInfo, class_info: ClassInfo) {
        var signature = method_info.declaration
        if signature == nil || !(signature is InterfaceMethodNode) {
            return
        }
        var typed_signature = signature as InterfaceMethodNode
        var type_parameters = this.typeParametersOf(class_info.typeParameters)
        var parameter_types: Vector<TypeInfo> = []
        for parameter in typed_signature.parameters {
            if parameter.declaredType != nil {
                var parameter_type = this.resolveTypeRef(parameter.declaredType, type_parameters)
                parameter_types.push(parameter_type)
                this.context.setNodeType(parameter.nodeId, parameter_type)
            } else {
                parameter_types.push(nil)
            }
        }
        var return_type = this.context.types.voidType()
        if typed_signature.returnType != nil {
            return_type = this.resolveTypeRef(typed_signature.returnType, type_parameters)
        }
        method_info.symbol.type = this.context.types.functionType(parameter_types, return_type)
    }

    copyTypeParameters(source: Map<string, TypeInfo>): Map<string, TypeInfo> {
        var out: Map<string, TypeInfo> = new Map<string, TypeInfo>()
        for name in source.keys() {
            out.set(name, source[name])
        }
        return out
    }

    /* ---------------------------------------------------------------- 函数与全局 */

    resolveFunctions() {
        for symbol in this.context.allFunctions {
            var declaration = symbol.declaration
            if declaration == nil || !(declaration is FunctionDeclNode) {
                continue
            }
            var function_decl = declaration as FunctionDeclNode
            this.context.currentSource = symbol.sourcePath
            this.context.currentPackage = symbol.packageName
            var type_parameters: Map<string, TypeInfo> = new Map<string, TypeInfo>()
            for parameter in function_decl.typeParameters {
                type_parameters.set(parameter.name,
                                    this.context.types.typeParameterType(parameter.name))
            }
            var parameter_types: Vector<TypeInfo> = []
            for parameter in function_decl.parameters {
                if parameter.declaredType != nil {
                    var parameter_type = this.resolveTypeRef(parameter.declaredType, type_parameters)
                    parameter_types.push(parameter_type)
                    this.context.setNodeType(parameter.nodeId, parameter_type)
                } else {
                    parameter_types.push(nil)
                }
            }
            var return_type = this.context.types.voidType()
            if function_decl.returnType != nil {
                return_type = this.resolveTypeRef(function_decl.returnType, type_parameters)
                this.context.setNodeType(function_decl.returnType.nodeId, return_type)
            }
            /* 泛型函数：调用点单态化之前，返回值按 any 处理 */
            if function_decl.typeParameters.length > 0 {
                return_type = this.context.types.anyType()
            }
            var extra_return_types: Vector<TypeInfo> = []
            for extra_ref in function_decl.extraReturnTypes {
                var extra_type = this.resolveTypeRef(extra_ref, type_parameters)
                extra_return_types.push(extra_type)
                this.context.setNodeType(extra_ref.nodeId, extra_type)
            }
            if extra_return_types.length > 0 {
                this.checkMultiReturnTypes(function_decl, return_type, extra_return_types)
                /* 多返回值：用独立的类型对象，避免与"同形参同返回"的单返回值函数
                 * 共用 TypeTable 缓存而丢掉多余的返回类型。 */
                var multi_type = TypeInfo.functionType(parameter_types, return_type)
                multi_type.extraReturnTypes = extra_return_types
                symbol.type = multi_type
            } else {
                symbol.type = this.context.types.functionType(parameter_types, return_type)
            }
        }
    }

    /* 多返回值签名的限制：内联值（POD 结构体 / 定长数组）无法放进 8 字节槽。 */
    checkMultiReturnTypes(declaration: FunctionDeclNode, first: TypeInfo,
                          extras: Vector<TypeInfo>) {
        if this.isInlineValueType(first) {
            this.errorAt(declaration, "S0087", "多返回值不支持结构体/定长数组作为第 1 个返回值")
        }
        for extra in extras {
            if this.isInlineValueType(extra) {
                this.errorAt(declaration, "S0087", "多返回值不支持结构体/定长数组元素（'" + extra.name + "'）")
            }
        }
    }

    isInlineValueType(type_info: TypeInfo): bool {
        if type_info == nil {
            return false
        }
        if type_info.isNativeArray() && type_info.fixedLength >= 0 {
            return true
        }
        if type_info.isClassType() && type_info.classInfo != nil &&
           type_info.classInfo.isPodStruct() {
            return true
        }
        return false
    }

    resolveGlobals() {
        for symbol in this.context.allGlobals {
            var declaration = symbol.declaration
            if declaration == nil || !(declaration is GlobalVarDeclNode) {
                continue
            }
            var global_decl = declaration as GlobalVarDeclNode
            this.context.currentSource = symbol.sourcePath
            this.context.currentPackage = symbol.packageName
            if global_decl.declaredType != nil {
                var empty: Map<string, TypeInfo> = new Map<string, TypeInfo>()
                symbol.type = this.resolveTypeRef(global_decl.declaredType, empty)
                this.context.setNodeType(global_decl.declaredType.nodeId, symbol.type)
            } else if global_decl.initializer == nil {
                this.errorAt(global_decl, "S0018", "全局变量 '" + global_decl.name + "' 缺少类型或初始值")
                symbol.type = this.context.types.anyType()
            }
        }
    }

    release() {
        this.aliasTypes.releaseAll()
        this.aliasInProgress.releaseAll()
    }
}
