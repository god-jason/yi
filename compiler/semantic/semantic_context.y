// ============================================================================
// compiler / semantic —— 语义分析上下文
//
// 所有语义子模块（声明收集、类型解析、表达式/语句检查、布局规划）共享这一份
// 状态，避免像旧实现那样把几十个字段挂在唯一的大类上。
//
// 节点结果表：
//   nodeTypes / nodeSymbols / nodeClasses 都按 nodeId 下标保存（nodeId 从 1 连续分配），
//   用 Vector 而不是 Map，查询是 O(1) 数组下标。
//   * nodeTypes：表达式/类型引用的解析结果
//   * nodeSymbols：标识符/成员/调用解析出的符号
//   * nodeClasses：new / cast / is / as 解析出的类信息
// ============================================================================

import "common" { DiagnosticSink }
import "frontend" { AliasDeclNode, AstNode, ProgramDeclNode }

export class SemanticContext {
    var target: TargetInfo
    var types: TypeTable
    var bag: DiagnosticSink
    /* 限定名 → 类信息（"fs.File"、"Vector"） */
    var classMap: Map<string, ClassInfo> = new Map<string, ClassInfo>()
    /* 短名 → 限定名列表（跨包同名时用于报歧义） */
    var shortNames: Map<string, Vector<string>> = new Map<string, Vector<string>>()
    /* 文件级作用域：源文件路径 → Scope */
    var fileScopes: Map<string, Scope> = new Map<string, Scope>()
    /* 包级作用域：包名 → Scope（同包不同文件的非 private 声明都在这里） */
    var packageScopes: Map<string, Scope> = new Map<string, Scope>()
    /* 每个文件的 import 别名表：源文件路径 → (别名 → 包名) */
    var fileImports: Map<string, Map<string, string>> = new Map<string, Map<string, string>>()
    /* 分组导入：源文件路径 → (别名 → 包限定名)，如 import "pkg" { open as openFile } */
    var fileMemberImports: Map<string, Map<string, string>> = new Map<string, Map<string, string>>()
    /* 分组导入的类型成员：源文件路径 → (本地名 → ClassInfo) */
    var fileImportedClasses: Map<string, Map<string, ClassInfo>> = new Map<string, Map<string, ClassInfo>>()
    /* 别名声明推迟到第二遍解析 */
    var aliasDeclarations: Vector<AliasDeclNode> = []
    /* 参与本次编译的语法树（按文件） */
    var programs: Vector<ProgramDeclNode> = []
    var globalScope: Scope
    /* 节点结果表 */
    var nodeTypes: Vector<TypeInfo> = []
    var nodeSymbols: Vector<Symbol> = []
    var nodeClasses: Vector<ClassInfo> = []
    /* 节点是否表示"类型引用"（模块.类 / 类名）：只有这类节点上的成员访问
     * 才走静态解析。它与 nodeClasses 必须分开：`(x as Foo)` 也会写 nodeClasses，
     * 但它的成员访问是实例访问。 */
    var nodeStaticClasses: Vector<ClassInfo> = []
    /* for-in 的循环变量符号（语句节点 → 符号）。循环变量不是独立声明语句，
     * 没有自己的 AST 节点，所以语义阶段单独记录，MIR 阶段据此分配 vreg。 */
    var foreachValueSymbols: Map<int, Symbol> = new Map<int, Symbol>()
    var foreachKeySymbols: Map<int, Symbol> = new Map<int, Symbol>()
    /* 解构声明 var (a, b, c) = expr 的变量符号（语句节点 → 符号列表） */
    var tupleSymbols: Map<int, Vector<Symbol>> = new Map<int, Vector<Symbol>>()
    /* 编译期常量（整数）：常量折叠、枚举值、数组长度 */
    var nodeIntValues: Map<int, int> = new Map<int, int>()
    var nodeIsConstant: Map<int, bool> = new Map<int, bool>()
    /* 当前分析位置 */
    var currentPackage: string = ""
    var currentSource: string = ""
    var currentClass: ClassInfo
    var currentFunction: Symbol
    var currentReturnType: TypeInfo
    /* 多返回值函数：第 2..n 个返回类型（`: (T1, T2)`），单返回值时为空 */
    var currentExtraReturnTypes: Vector<TypeInfo> = []
    var currentScope: Scope
    var typeParameters: Map<string, TypeInfo> = new Map<string, TypeInfo>()
    var loopDepth: int = 0
    /* 所有已解析的类（按声明顺序），布局与代码生成遍历用 */
    var allClasses: Vector<ClassInfo> = []
    /* 全局函数与全局变量的符号表（按包限定名） */
    var globalFunctions: Map<string, Symbol> = new Map<string, Symbol>()
    var globalVariables: Map<string, Symbol> = new Map<string, Symbol>()
    /* 按声明顺序保存全部重载：后端生成代码时逐个遍历 */
    var allFunctions: Vector<Symbol> = []
    var allGlobals: Vector<Symbol> = []

    init(target: TargetInfo, bag: DiagnosticSink) {
        this.target = target
        this.bag = bag
        this.types = new TypeTable(target.wordSize)
        this.classMap = new Map<string, ClassInfo>()
        this.shortNames = new Map<string, Vector<string>>()
        this.fileScopes = new Map<string, Scope>()
        this.packageScopes = new Map<string, Scope>()
        this.fileImports = new Map<string, Map<string, string>>()
        this.fileMemberImports = new Map<string, Map<string, string>>()
        this.fileImportedClasses = new Map<string, Map<string, ClassInfo>>()
        this.aliasDeclarations = []
        this.programs = []
        this.globalScope = new Scope(nil, 0)
        this.nodeTypes = []
        this.nodeSymbols = []
        this.nodeClasses = []
        this.nodeStaticClasses = []
        this.foreachValueSymbols = new Map<int, Symbol>()
        this.foreachKeySymbols = new Map<int, Symbol>()
        this.tupleSymbols = new Map<int, Vector<Symbol>>()
        this.nodeIntValues = new Map<int, int>()
        this.nodeIsConstant = new Map<int, bool>()
        this.currentPackage = ""
        this.currentSource = ""
        this.currentClass = nil
        this.currentFunction = nil
        this.currentReturnType = nil
        this.currentExtraReturnTypes = []
        this.currentScope = this.globalScope
        this.typeParameters = new Map<string, TypeInfo>()
        this.loopDepth = 0
        this.allClasses = []
        this.globalFunctions = new Map<string, Symbol>()
        this.globalVariables = new Map<string, Symbol>()
        this.allFunctions = []
        this.allGlobals = []
    }

    /* 保证节点结果表长度足够（nodeId 从 1 开始，索引 0 留空）。 */
    ensureNodeCapacity(node_id: int) {
        while this.nodeTypes.length <= node_id {
            this.nodeTypes.push(nil)
            this.nodeSymbols.push(nil)
            this.nodeClasses.push(nil)
            this.nodeStaticClasses.push(nil)
        }
    }

    setNodeType(node_id: int, type: TypeInfo) {
        this.ensureNodeCapacity(node_id)
        this.nodeTypes[node_id] = type
    }

    nodeType(node_id: int): TypeInfo {
        if node_id < 0 || node_id >= this.nodeTypes.length {
            return nil
        }
        return this.nodeTypes[node_id]
    }

    setNodeSymbol(node_id: int, symbol: Symbol) {
        this.ensureNodeCapacity(node_id)
        this.nodeSymbols[node_id] = symbol
    }

    nodeSymbol(node_id: int): Symbol {
        if node_id < 0 || node_id >= this.nodeSymbols.length {
            return nil
        }
        return this.nodeSymbols[node_id]
    }

    setNodeClass(node_id: int, class_info: ClassInfo) {
        this.ensureNodeCapacity(node_id)
        this.nodeClasses[node_id] = class_info
    }

    nodeClass(node_id: int): ClassInfo {
        if node_id < 0 || node_id >= this.nodeClasses.length {
            return nil
        }
        return this.nodeClasses[node_id]
    }

    /* 标记节点为"类型引用"（模块.类）：其成员访问按静态成员解析。 */
    setNodeStaticClass(node_id: int, class_info: ClassInfo) {
        this.ensureNodeCapacity(node_id)
        this.nodeStaticClasses[node_id] = class_info
    }

    nodeStaticClass(node_id: int): ClassInfo {
        if node_id < 0 || node_id >= this.nodeStaticClasses.length {
            return nil
        }
        return this.nodeStaticClasses[node_id]
    }

    setNodeConstant(node_id: int, value: int) {
        this.nodeIntValues.set(node_id, value)
        this.nodeIsConstant.set(node_id, true)
    }

    nodeConstant(node_id: int): int {
        if this.nodeIsConstant.has(node_id) {
            return this.nodeIntValues[node_id]
        }
        return 0
    }

    isNodeConstant(node_id: int): bool {
        return this.nodeIsConstant.has(node_id)
    }

    /* ---------------------------------------------------------------- 类注册 */

    registerClass(class_info: ClassInfo): bool {
        if this.classMap.has(class_info.qualifiedName) {
            return false
        }
        this.classMap.set(class_info.qualifiedName, class_info)
        this.allClasses.push(class_info)
        if this.shortNames.has(class_info.name) {
            var list = this.shortNames[class_info.name]
            list.push(class_info.qualifiedName)
        } else {
            var new_list: Vector<string> = []
            new_list.push(class_info.qualifiedName)
            this.shortNames.set(class_info.name, new_list)
        }
        return true
    }

    findClass(name: string): ClassInfo {
        if this.classMap.has(name) {
            return this.classMap[name]
        }
        /* 短名：同一包内唯一才返回，避免跨包同名悄悄选中错误的类 */
        if this.shortNames.has(name) {
            var candidates = this.shortNames[name]
            if candidates.length == 1 {
                return this.classMap[candidates[0]]
            }
        }
        return nil
    }

    /* 在当前包内找短名；找不到再退回唯一短名。 */
    findClassInPackage(name: string, package_name: string): ClassInfo {
        var qualified = qualify_name(package_name, name)
        if this.classMap.has(qualified) {
            return this.classMap[qualified]
        }
        /* runtime 基础库自动并入（容器/字符串/错误等内建类不需要 import） */
        if package_name != "runtime" && name.indexOf(".") < 0 {
            var runtime_qualified = qualify_name("runtime", name)
            if this.classMap.has(runtime_qualified) {
                return this.classMap[runtime_qualified]
            }
        }
        return nil
    }

    /* 严格模块解析（规范 11.1）：
     *   * 无前缀类型名：同包 + runtime 自动并入 + 当前文件的分组导入；
     *   * "模块.类"：模块必须先在当前文件 import 过（别名/整包导入）；
     *   * 不再按"全局唯一短名"跨包兜底。
     * 跨包可见性（export）由调用方用 reportCrossPackageExport 报告。 */
    lookupClass(name: string, package_name: string, source_path: string): ClassInfo {
        if name.indexOf(".") < 0 {
            var local_class = this.findClassInPackage(name, package_name)
            if local_class != nil {
                return local_class
            }
            if this.fileImportedClasses.has(source_path) {
                var imported_map = this.fileImportedClasses[source_path]
                if imported_map.has(name) {
                    return imported_map[name]
                }
            }
            return nil
        }
        var dot = name.indexOf(".")
        var module_alias = name.substring(0, dot)
        var member = name.substring(dot + 1, name.length - dot - 1)
        var imported_package = this.lookupImport(source_path, module_alias)
        if module_alias == "runtime" && imported_package.length == 0 {
            imported_package = "runtime"
        }
        if imported_package.length == 0 {
            return nil
        }
        var qualified = qualify_name(imported_package, member)
        if this.classMap.has(qualified) {
            return this.classMap[qualified]
        }
        return nil
    }

    /* 跨模块引用未 export 的顶层符号报 S0060；同包与 runtime 豁免。 */
    reportCrossPackageExport(exported: bool, symbol_package: string, name: string,
                             source_path: string, node: AstNode) {
        if exported {
            return
        }
        if symbol_package == package_of_path(source_path) {
            return
        }
        if symbol_package == "runtime" {
            return
        }
        var line = 1
        var column = 1
        if node != nil && node.location != nil {
            line = node.location.line
            column = node.location.column
        }
        this.bag.error(source_path, line, column, "S0060",
                       "符号 '" + name + "' 未导出（需要 export），不能跨模块使用")
    }

    registerImportedClass(source_path: string, local_name: string, class_info: ClassInfo) {
        if !this.fileImportedClasses.has(source_path) {
            this.fileImportedClasses.set(source_path, new Map<string, ClassInfo>())
        }
        this.fileImportedClasses[source_path].set(local_name, class_info)
    }

    /* ---------------------------------------------------------------- 作用域 */

    pushScope(): Scope {
        var scope = new Scope(this.currentScope, this.currentScope.depth + 1)
        this.currentScope = scope
        return scope
    }

    popScope() {
        if this.currentScope != nil && this.currentScope.parent != nil {
            this.currentScope = this.currentScope.parent
        }
    }

    fileScope(path: string): Scope {
        if this.fileScopes.has(path) {
            return this.fileScopes[path]
        }
        var package_name = package_of_path(path)
        var parent_scope = this.packageScope(package_name)
        var scope = new Scope(parent_scope, 1)
        this.fileScopes.set(path, scope)
        return scope
    }

    /* 包级作用域：同包所有文件的非 private 声明共享。 */
    packageScope(package_name: string): Scope {
        if this.packageScopes.has(package_name) {
            return this.packageScopes[package_name]
        }
        var scope = new Scope(this.globalScope, 0)
        this.packageScopes.set(package_name, scope)
        return scope
    }

    /* 登记 import 别名（同一文件内后写的别名覆盖先写的）。 */
    registerImport(source_path: string, alias_name: string, package_name: string) {
        if !this.fileImports.has(source_path) {
            this.fileImports.set(source_path, new Map<string, string>())
        }
        var mapping = this.fileImports[source_path]
        mapping.set(alias_name, package_name)
    }

    lookupImport(source_path: string, alias_name: string): string {
        if !this.fileImports.has(source_path) {
            return ""
        }
        var mapping = this.fileImports[source_path]
        if mapping.has(alias_name) {
            return mapping[alias_name]
        }
        return ""
    }

    /* 分组导入 import "pkg" { member as alias }：登记"别名 → 包限定名"，
     * 声明收集结束后由 DeclarationCollector 把符号按别名放进文件作用域。 */
    registerMemberImport(source_path: string, alias_name: string, qualified_name: string) {
        if !this.fileMemberImports.has(source_path) {
            this.fileMemberImports.set(source_path, new Map<string, string>())
        }
        this.fileMemberImports[source_path].set(alias_name, qualified_name)
    }

    /* runtime 是基础库：任何包都可以裸写它的符号（print / assert / panic 等）。 */
    lookupRuntimeSymbol(name: string): Symbol {
        if this.packageScopes.has("runtime") {
            return this.packageScopes["runtime"].lookupLocal(name)
        }
        return nil
    }

    /* 统一查找：当前作用域链 → runtime 豁免。 */
    lookupSymbol(name: string): Symbol {
        var symbol = this.currentScope.lookup(name)
        if symbol != nil {
            return symbol
        }
        return this.lookupRuntimeSymbol(name)
    }

    /* ---------------------------------------------------------------- 释放 */

    /* 语义阶段结束：断开类信息与节点结果的引用，让 ARC 立刻回收。
     * 这里统一用 releaseAll() 而不是 clear()：clear() 只把长度归零，
     * 缓冲里每个元素仍各占一个引用计数（等于没释放）。 */
    release() {
        for class_info in this.allClasses {
            class_info.declaration = nil
            class_info.baseClass = nil
            class_info.interfaces.releaseAll()
            class_info.interfaceMethods.releaseAll()
            class_info.fields.releaseAll()
            class_info.methods.releaseAll()
            class_info.fieldMap.releaseAll()
            class_info.methodMap.releaseAll()
            class_info.enumValues.releaseAll()
            class_info.enumNames.releaseAll()
        }
        this.allClasses.releaseAll()
        this.classMap.releaseAll()
        this.shortNames.releaseAll()
        this.fileScopes.releaseAll()
        this.packageScopes.releaseAll()
        this.fileImports.releaseAll()
        this.fileMemberImports.releaseAll()
        this.fileImportedClasses.releaseAll()
        this.aliasDeclarations.releaseAll()
        this.programs.releaseAll()
        this.nodeTypes.releaseAll()
        this.nodeSymbols.releaseAll()
        this.nodeClasses.releaseAll()
        this.nodeStaticClasses.releaseAll()
        this.foreachValueSymbols.releaseAll()
        this.foreachKeySymbols.releaseAll()
        this.tupleSymbols.releaseAll()
        this.nodeIntValues.clear()
        this.nodeIsConstant.clear()
        this.globalFunctions.releaseAll()
        this.globalVariables.releaseAll()
        this.allFunctions.releaseAll()
        this.allGlobals.releaseAll()
        this.typeParameters.releaseAll()
        this.currentClass = nil
        this.currentFunction = nil
        this.currentReturnType = nil
        this.currentExtraReturnTypes = []
        this.currentScope = nil
        this.globalScope = nil
    }
}
