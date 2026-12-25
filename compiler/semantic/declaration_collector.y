// ============================================================================
// compiler / semantic —— 声明收集（第一遍）
//
// 只做"登记"，不解析类型：
//   * 为每个 class / struct / interface / enum 建立 ClassInfo 骨架（成员名、修饰符）；
//   * 为函数、全局变量登记符号（重载合并到同一个函数组）；
//   * 记录 import 别名与别名声明，供第二遍解析。
//
// 为什么必须分两遍：
//   类型解析需要看到"所有"类型名（先声明后使用、跨文件互相引用、递归类型），
//   因此第一遍先把名字全部登记，第二遍再做类型解析与成员布局。
// ============================================================================

import "frontend" { AliasDeclNode, AstNode, ClassDeclNode, DeclNode, EnumDeclNode, FunctionDeclNode, GlobalVarDeclNode, ImportDeclNode, InterfaceDeclNode, ProgramDeclNode, Visibility }

export class DeclarationCollector {
    var context: SemanticContext

    init(context: SemanticContext) {
        this.context = context
    }

    collect(programs: Vector<ProgramDeclNode>) {
        this.context.programs = programs
        for program in programs {
            var package_name = package_of_path(program.sourcePath)
            this.context.currentPackage = package_name
            this.context.currentSource = program.sourcePath
            var file_scope = this.context.fileScope(program.sourcePath)
            var package_scope = this.context.packageScope(package_name)
            var decl_index = 0
            for declaration in program.declarations {
                decl_index += 1
                this.declareTopLevel(declaration, package_scope, file_scope,
                                     package_name, program.sourcePath)
            }
        }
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

    declareTopLevel(declaration: DeclNode, package_scope: Scope, file_scope: Scope,
                    package_name: string, source_path: string) {
        if declaration == nil {
            return
        }
        if declaration is ClassDeclNode {
            var class_declaration = declaration as ClassDeclNode
            var class_kind = ClassKind.CkClass
            if class_declaration.isStruct {
                class_kind = ClassKind.CkStruct
            }
            this.declareClass(class_declaration, class_kind, package_name, source_path)
            return
        }
        if declaration is InterfaceDeclNode {
            this.declareInterface(declaration as InterfaceDeclNode, package_name, source_path)
            return
        }
        if declaration is EnumDeclNode {
            this.declareEnum(declaration as EnumDeclNode, package_name, source_path)
            return
        }
        if declaration is AliasDeclNode {
            this.context.aliasDeclarations.push(declaration as AliasDeclNode)
            return
        }
        if declaration is FunctionDeclNode {
            this.declareFunction(declaration as FunctionDeclNode, package_scope, file_scope,
                                 package_name, source_path)
            return
        }
        if declaration is GlobalVarDeclNode {
            this.declareGlobal(declaration as GlobalVarDeclNode, package_scope, file_scope,
                               package_name, source_path)
            return
        }
        if declaration is ImportDeclNode {
            this.declareImport(declaration as ImportDeclNode, source_path)
            return
        }
        /* test 块不参与类型检查登记，由后续阶段单独处理 */
    }

    declareImport(declaration: ImportDeclNode, source_path: string) {
        /* 相对文件导入只把文件并入编译，不产生模块前缀 */
        if declaration.modulePath.endsWith(".y") || declaration.modulePath.startsWith("./") ||
           declaration.modulePath.startsWith("../") {
            return
        }
        var package_name = package_of_import(declaration.modulePath)
        /* 分组导入 import "pkg" { member as alias }：成员推迟到声明收集结束后登记 */
        if declaration.members.length > 0 {
            var member_index = 0
            while member_index < declaration.members.length {
                var member_name = declaration.members[member_index]
                var local_name = member_name
                if member_index < declaration.memberAliases.length {
                    local_name = declaration.memberAliases[member_index]
                }
                this.context.registerMemberImport(source_path, local_name,
                                                  qualify_name(package_name, member_name))
                member_index += 1
            }
            return
        }
        var alias_name = declaration.moduleAlias
        if alias_name.length == 0 {
            alias_name = module_alias_of(declaration.modulePath)
        }
        this.context.registerImport(source_path, alias_name, package_name)
    }

    /* 分组导入：先登记类型成员（签名解析前），函数与全局成员随后登记。 */
    resolveTypeMemberImports() {
        for source_path in this.context.fileMemberImports.keys() {
            var aliases = this.context.fileMemberImports[source_path]
            this.context.currentSource = source_path
            this.context.currentPackage = package_of_path(source_path)
            for local_name in aliases.keys() {
                var qualified = aliases[local_name]
                if this.context.classMap.has(qualified) {
                    this.defineImportedClass(this.context.classMap[qualified],
                                             local_name, source_path)
                }
            }
        }
    }

    /* 分组导入：把 pkg 的成员按别名放进各文件的文件作用域（必须等所有
     * 文件都登记完，才能查到跨文件的声明）。 */
    resolveMemberImports() {
        for source_path in this.context.fileMemberImports.keys() {
            var aliases = this.context.fileMemberImports[source_path]
            var file_scope = this.context.fileScope(source_path)
            this.context.currentSource = source_path
            this.context.currentPackage = package_of_path(source_path)
            for local_name in aliases.keys() {
                var qualified = aliases[local_name]
                var target = this.context.globalFunctions[qualified]
                if target != nil {
                    this.defineImportedSymbol(target, local_name, source_path, file_scope)
                    continue
                }
                var global_variable = this.context.globalVariables[qualified]
                if global_variable != nil {
                    this.defineImportedSymbol(global_variable, local_name, source_path, file_scope)
                    continue
                }
                if this.context.classMap.has(qualified) {
                    /* 类型成员已在 resolveTypeMemberImports 中登记 */
                    continue
                }
                this.errorAt(nil, "S0089", "包成员 '" + qualified + "' 不存在")
            }
        }
    }

    /* 分组导入类型成员：按别名登记到当前文件，并检查跨包 export。 */
    defineImportedClass(original: ClassInfo, local_name: string, source_path: string) {
        if original.packageName != package_of_path(source_path) && !original.isExported &&
           original.packageName != "runtime" {
            this.errorAt(original.declaration, "S0060", "类型 '" + original.name +
                         "' 未导出（需要 export），不能跨模块导入")
            return
        }
        this.context.registerImportedClass(source_path, local_name, original)
    }

    /* 用别名重新登记导入的符号：type/declaration/qualifiedName 沿用原符号，
     * 这样名字解析命中别名，而 MIR 与后端仍生成原来的全局符号。 */
    defineImportedSymbol(original: Symbol, local_name: string, source_path: string,
                         file_scope: Scope) {
        if original.packageName != package_of_path(source_path) &&
           original.packageName != "runtime" && !original.isExported {
            this.errorAt(original.declaration, "S0060", "成员 '" + original.name +
                         "' 未导出（需要 export），不能跨模块导入")
            return
        }
        if original.isPrivate && original.sourcePath != source_path {
            this.errorAt(original.declaration, "S0080", "成员 '" + original.name +
                         "' 是 private，不能被其它文件导入")
            return
        }
        if original.visibility == Visibility.VtProtected &&
           original.packageName != package_of_path(source_path) {
            this.errorAt(original.declaration, "S0080", "成员 '" + original.name +
                         "' 是 protected，不能跨包导入")
            return
        }
        var imported = new Symbol(local_name, original.kind)
        imported.type = original.type
        imported.declaration = original.declaration
        imported.packageName = original.packageName
        imported.sourcePath = original.sourcePath
        imported.visibility = original.visibility
        imported.isPrivate = original.isPrivate
        imported.isVariadic = original.isVariadic
        imported.ownerClass = original.ownerClass
        imported.overloads = original.overloads
        imported.qualifiedName = original.qualifiedName
        if !file_scope.define(imported) {
            this.errorAt(original.declaration, "S0084", "导入别名 '" + local_name + "' 与已有声明重名")
        }
    }

    declareClass(declaration: ClassDeclNode, kind: int, package_name: string, source_path: string) {
        var class_info = new ClassInfo(declaration.name, kind, package_name, source_path)
        class_info.declaration = declaration
        class_info.isExported = declaration.visibility == Visibility.VtExport
        for parameter in declaration.typeParameters {
            class_info.typeParameters.push(parameter.name)
        }
        if !this.context.registerClass(class_info) {
            this.errorAt(declaration, "S0001", "重复定义的类型 '" + declaration.name + "'")
            return
        }
        this.declareFields(class_info, declaration)
        this.declareMethods(class_info, declaration)
    }

    declareFields(class_info: ClassInfo, declaration: ClassDeclNode) {
        for field in declaration.fields {
            var field_info = new FieldInfo(field.name, nil, class_info)
            field_info.isWeak = field.isWeak
            field_info.isStatic = field.isStatic
            field_info.isPrivate = field.isPrivate || field.visibility == Visibility.VtPrivate
            field_info.visibility = field.visibility
            field_info.declaration = field
            /* 字段符号：成员访问解析与代码生成都通过它拿类型 */
            var field_symbol = new Symbol(field.name, SymbolKind.SkField)
            field_symbol.ownerClass = class_info
            field_symbol.isMutable = true
            field_symbol.isPrivate = field_info.isPrivate
            field_symbol.visibility = field.visibility
            field_symbol.declaration = field
            field_symbol.packageName = class_info.packageName
            field_symbol.sourcePath = class_info.sourcePath
            field_symbol.qualifiedName = qualify_name(class_info.packageName,
                                                      class_info.name + "_" + field.name)
            field_info.symbol = field_symbol
            if !class_info.addField(field_info) {
                this.errorAt(field, "S0002", "重复定义的字段 '" + field.name + "'")
            }
        }
    }

    declareMethods(class_info: ClassInfo, declaration: ClassDeclNode) {
        for method in declaration.methods {
            var method_info = new MethodInfo(method.name, class_info)
            method_info.isStatic = method.isStatic
            method_info.isOverride = method.isOverride
            method_info.isConstructor = method.isConstructor
            method_info.isDestructor = method.isDestructor
            method_info.accessorKind = method.accessorKind
            method_info.visibility = method.visibility
            method_info.declaration = method
            var symbol = new Symbol(method.name, SymbolKind.SkMethod)
            symbol.declaration = method
            symbol.ownerClass = class_info
            symbol.packageName = class_info.packageName
            symbol.sourcePath = class_info.sourcePath
            symbol.isPrivate = method.isPrivate || method.visibility == Visibility.VtPrivate
            symbol.visibility = method.visibility
            symbol.qualifiedName = qualify_name(class_info.packageName,
                                                class_info.name + "_" + method.name)
            for parameter in method.parameters {
                if parameter.isVariadic {
                    symbol.isVariadic = true
                }
            }
            method_info.symbol = symbol
            class_info.addMethod(method_info)
        }
    }

    declareInterface(declaration: InterfaceDeclNode, package_name: string, source_path: string) {
        var interface_info = new ClassInfo(declaration.name, ClassKind.CkInterface,
                                           package_name, source_path)
        interface_info.declaration = declaration
        interface_info.isExported = declaration.visibility == Visibility.VtExport
        if !this.context.registerClass(interface_info) {
            this.errorAt(declaration, "S0001", "重复定义的类型 '" + declaration.name + "'")
            return
        }
        for signature in declaration.methods {
            var method_info = new MethodInfo(signature.name, interface_info)
            method_info.declaration = signature
            var symbol = new Symbol(signature.name, SymbolKind.SkMethod)
            symbol.declaration = signature
            symbol.ownerClass = interface_info
            symbol.packageName = package_name
            symbol.sourcePath = source_path
            for parameter in signature.parameters {
                if parameter.isVariadic {
                    symbol.isVariadic = true
                }
            }
            method_info.symbol = symbol
            interface_info.addMethod(method_info)
            interface_info.interfaceMethods.push(method_info)
        }
    }

    declareEnum(declaration: EnumDeclNode, package_name: string, source_path: string) {
        var enum_info = new ClassInfo(declaration.name, ClassKind.CkEnum, package_name, source_path)
        enum_info.declaration = declaration
        enum_info.isExported = declaration.visibility == Visibility.VtExport
        if !this.context.registerClass(enum_info) {
            this.errorAt(declaration, "S0001", "重复定义的类型 '" + declaration.name + "'")
            return
        }
        for member in declaration.members {
            if enum_info.enumValues.has(member.name) {
                this.errorAt(member, "S0003", "重复定义的枚举成员 '" + member.name + "'")
                continue
            }
            enum_info.enumValues.set(member.name, member.value)
            enum_info.enumNames.push(member.name)
        }
    }

    declareFunction(declaration: FunctionDeclNode, package_scope: Scope, file_scope: Scope,
                    package_name: string, source_path: string) {
        var symbol = new Symbol(declaration.name, SymbolKind.SkFunction)
        symbol.declaration = declaration
        symbol.packageName = package_name
        symbol.sourcePath = source_path
        symbol.isExported = declaration.visibility == Visibility.VtExport
        symbol.isPrivate = declaration.isPrivate
        symbol.visibility = declaration.visibility
        symbol.qualifiedName = qualify_name(package_name, declaration.name)
        for parameter in declaration.parameters {
            if parameter.isVariadic {
                symbol.isVariadic = true
            }
        }
        var target_scope = package_scope
        if declaration.isPrivate {
            target_scope = file_scope
        }
        if !target_scope.define(symbol) {
            this.errorAt(declaration, "S0004", "重复定义的函数 '" + declaration.name + "'")
            return
        }
        this.context.allFunctions.push(symbol)
        if !this.context.globalFunctions.has(symbol.qualifiedName) {
            this.context.globalFunctions.set(symbol.qualifiedName, symbol)
        }
    }

    declareGlobal(declaration: GlobalVarDeclNode, package_scope: Scope, file_scope: Scope,
                  package_name: string, source_path: string) {
        var symbol = new Symbol(declaration.name, SymbolKind.SkGlobal)
        symbol.declaration = declaration
        symbol.packageName = package_name
        symbol.sourcePath = source_path
        symbol.isMutable = declaration.isMutable
        symbol.isWeak = declaration.isWeak
        symbol.isExported = declaration.visibility == Visibility.VtExport
        symbol.isPrivate = declaration.isPrivate
        symbol.visibility = declaration.visibility
        symbol.qualifiedName = qualify_name(package_name, declaration.name)
        var target_scope = package_scope
        if declaration.isPrivate {
            target_scope = file_scope
        }
        if !target_scope.define(symbol) {
            this.errorAt(declaration, "S0005", "重复定义的全局变量 '" + declaration.name + "'")
            return
        }
        this.context.globalVariables.set(symbol.qualifiedName, symbol)
        this.context.allGlobals.push(symbol)
    }
}
