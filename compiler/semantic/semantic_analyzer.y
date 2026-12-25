// ============================================================================
// compiler / semantic —— 语义分析编排
//
// 固定顺序：
//   1) 声明收集        —— 登记所有类型名、函数、全局（第一遍）
//   2) 类型解析        —— 继承、别名、字段/方法/函数签名（第二遍）
//   3) 布局规划        —— 字段偏移、对象大小、虚表槽、接口表
//   4) 全局变量初始化  —— 检查初始值类型
//   5) 函数与方法体    —— 表达式/语句检查（最耗时，逐函数进行）
//
// 任何一步出现错误都继续往下走（收集尽可能多的诊断），最后按错误数判定失败。
// ============================================================================

import "common" { DiagnosticSink }
import "frontend" { FieldDeclNode, FunctionDeclNode, GlobalVarDeclNode, MethodDeclNode, ProgramDeclNode, TypeParameterNode }

export class SemanticAnalyzer {
    var context: SemanticContext
    var collector: DeclarationCollector
    var typeResolver: TypeResolver
    var layoutPlanner: LayoutPlanner
    var expressions: ExpressionChecker
    var access: AccessChecker
    var statements: StatementChecker

    init(target: TargetInfo, bag: DiagnosticSink) {
        this.context = new SemanticContext(target, bag)
        this.collector = new DeclarationCollector(this.context)
        this.typeResolver = new TypeResolver(this.context)
        this.layoutPlanner = new LayoutPlanner(this.context)
        this.expressions = new ExpressionChecker(this.context)
        this.access = new AccessChecker(this.context)
        this.statements = new StatementChecker(this.context)
        /* 注入相互依赖（构造期无法自底向上解决） */
        this.expressions.accessChecker = this.access
        this.expressions.statementChecker = this.statements
        this.access.expressions = this.expressions
        this.access.typeResolver = this.typeResolver
        this.statements.expressions = this.expressions
        this.statements.typeResolver = this.typeResolver
    }

    analyze(programs: Vector<ProgramDeclNode>): bool {
        this.collector.collect(programs)
        /* 分组导入的类型成员必须在签名解析前登记（类型注解里会用到） */
        this.collector.resolveTypeMemberImports()
        this.typeResolver.resolveAll()
        /* 函数/全局变量别名必须在签名解析之后：别名符号要带上解析好的类型 */
        this.collector.resolveMemberImports()
        this.layoutPlanner.planAll()
        this.checkGlobals()
        this.checkFieldInitializers()
        this.checkFunctionBodies()
        return !this.context.bag.hasErrors()
    }

    /* 类字段初始化器：与全局变量初始值同理，必须在 MIR 生成前完成表达式
     * 类型检查（写入 context.nodeTypes）。此前缺少这一步，导致带初始值的
     * 字段（new Map / [] 等）在 MIR 降级时拿不到类型，自举后直接崩。 */
    checkFieldInitializers() {
        for class_info in this.context.allClasses {
            if class_info.isInterface() || class_info.isEnum() {
                continue
            }
            this.context.currentSource = class_info.sourcePath
            this.context.currentPackage = class_info.packageName
            this.context.currentClass = class_info
            this.context.currentFunction = nil
            this.context.currentReturnType = nil
            this.context.currentScope = this.context.fileScope(class_info.sourcePath)
            var type_parameters: Map<string, TypeInfo> = new Map<string, TypeInfo>()
            for parameter_name in class_info.typeParameters {
                type_parameters.set(parameter_name,
                                    this.context.types.typeParameterType(parameter_name))
            }
            this.context.typeParameters = type_parameters
            for field_info in class_info.fields {
                if field_info.isStatic {
                    continue
                }
                var field_decl = field_info.declaration
                if field_decl == nil || !(field_decl is FieldDeclNode) {
                    continue
                }
                var typed_field = field_decl as FieldDeclNode
                if typed_field.initializer == nil {
                    continue
                }
                var initializer_type = this.expressions.checkExpression(
                    typed_field.initializer, field_info.type)
                if field_info.type != nil && initializer_type != nil &&
                   !field_info.type.isAssignableFrom(initializer_type) {
                    this.context.bag.error(class_info.sourcePath,
                                           typed_field.location.line,
                                           typed_field.location.column,
                                           "S0101",
                                           "字段 '" + field_info.name + "' 的初始值类型 '" +
                                           initializer_type.name + "' 与声明类型 '" +
                                           field_info.type.name + "' 不兼容")
                }
            }
        }
    }

    /* 全局变量初始值：类型来自声明或初始值推断。 */
    checkGlobals() {
        for symbol in this.context.allGlobals {
            var declaration = symbol.declaration
            if declaration == nil || !(declaration is GlobalVarDeclNode) {
                continue
            }
            var global_decl = declaration as GlobalVarDeclNode
            this.context.currentSource = symbol.sourcePath
            this.context.currentPackage = symbol.packageName
            this.context.currentScope = this.context.fileScope(symbol.sourcePath)
            this.context.currentClass = nil
            this.context.currentFunction = nil
            this.context.currentReturnType = nil
            if global_decl.initializer != nil {
                var initializer_type = this.expressions.checkExpression(global_decl.initializer, symbol.type)
                if symbol.type == nil {
                    symbol.type = initializer_type
                } else if initializer_type != nil && !symbol.type.isAssignableFrom(initializer_type) {
                    this.context.bag.error(symbol.sourcePath,
                                           global_decl.location.line,
                                           global_decl.location.column,
                                           "S0100",
                                           "全局变量 '" + symbol.name + "' 的初始值类型 '" +
                                           initializer_type.name + "' 与声明类型 '" +
                                           symbol.type.name + "' 不兼容")
                }
            }
        }
    }

    checkFunctionBodies() {
        for symbol in this.context.allFunctions {
            this.checkFunction(symbol)
        }
        for class_info in this.context.allClasses {
            if class_info.isInterface() || class_info.isEnum() {
                continue
            }
            for method_info in class_info.methods {
                this.checkMethod(class_info, method_info)
            }
        }
    }

    checkFunction(symbol: Symbol) {
        var declaration = symbol.declaration
        if declaration == nil || !(declaration is FunctionDeclNode) {
            return
        }
        var function_decl = declaration as FunctionDeclNode
        if function_decl.body == nil {
            return
        }
        this.context.currentSource = symbol.sourcePath
        this.context.currentPackage = symbol.packageName
        this.context.currentClass = nil
        this.context.currentFunction = symbol
        this.context.currentScope = this.context.fileScope(symbol.sourcePath)
        this.context.typeParameters = this.typeParameterMap(function_decl.typeParameters)
        this.statements.checkFunctionBody(symbol, function_decl)
    }

    checkMethod(class_info: ClassInfo, method_info: MethodInfo) {
        var declaration = method_info.declaration
        if declaration == nil || !(declaration is MethodDeclNode) {
            return
        }
        var method_decl = declaration as MethodDeclNode
        if method_decl.body == nil {
            return
        }
        this.context.currentSource = class_info.sourcePath
        this.context.currentPackage = class_info.packageName
        this.context.currentClass = class_info
        this.context.currentFunction = method_info.symbol
        this.context.currentScope = this.context.fileScope(class_info.sourcePath)
        /* 方法体可见的类型参数 = 类的类型参数 + 方法自己的类型参数 */
        var type_parameters: Map<string, TypeInfo> = new Map<string, TypeInfo>()
        for parameter_name in class_info.typeParameters {
            type_parameters.set(parameter_name,
                                this.context.types.typeParameterType(parameter_name))
        }
        for parameter in method_decl.typeParameters {
            type_parameters.set(parameter.name,
                                this.context.types.typeParameterType(parameter.name))
        }
        this.context.typeParameters = type_parameters
        this.statements.checkFunctionBody(method_info.symbol, method_decl)
    }

    typeParameterMap(parameters: Vector<TypeParameterNode>): Map<string, TypeInfo> {
        var type_parameters: Map<string, TypeInfo> = new Map<string, TypeInfo>()
        for parameter in parameters {
            type_parameters.set(parameter.name, this.context.types.typeParameterType(parameter.name))
        }
        return type_parameters
    }

    /* 入口函数校验：非库模式下必须有 main。 */
    hasMainFunction(): bool {
        var qualified = qualify_name(this.context.currentPackage, "main")
        if this.context.globalFunctions.has(qualified) {
            return true
        }
        if this.context.globalFunctions.has("main") {
            return true
        }
        var runtime_main = this.context.globalFunctions.has("runtime.main")
        return runtime_main
    }

    release() {
        /* 允许重复调用：驱动在语义阶段结束（MIR 生成完）就先释放一次，
         * 避免 AST / 符号表与机器码同时驻留；函数返回时还会再调一次，
         * 这里保证第二次是空操作。 */
        if this.context == nil {
            return
        }
        this.collector = nil
        this.typeResolver.release()
        this.typeResolver = nil
        this.layoutPlanner = nil
        this.expressions = nil
        this.access = nil
        this.statements = nil
        this.context.release()
        this.context = nil
    }
}
