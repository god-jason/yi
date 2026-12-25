// ============================================================================
// compiler / frontend —— 声明 AST
//
// 覆盖：程序、函数、方法、类/结构体、接口、枚举、别名、全局变量、import、test。
//
// 继承层次：
//   DeclNode
//     ├── FunctionDeclNode        顶层函数
//     │     └── MethodDeclNode    类方法（增加 static/override/访问器信息）
//     ├── ClassDeclNode           class / struct
//     ├── InterfaceDeclNode
//     ├── EnumDeclNode
//     ├── AliasDeclNode
//     ├── GlobalVarDeclNode
//     ├── ImportDeclNode
//     └── TestDeclNode
//
// 注意：class 与 struct 用同一个节点（isStruct 区分），因为二者的布局与语义
// 在 YI 里完全一致，只有"成员字段命名风格"不同。
// ============================================================================

import "common" { SourceLocation }

export class ParameterNode extends AstNode {
    var name: string = ""
    var declaredType: TypeRefNode
    var defaultValue: ExprNode
    var isVariadic: bool = false

    init(location: SourceLocation, name: string, declared_type: TypeRefNode, default_value: ExprNode) {
        super(location)
        this.name = name
        this.declaredType = declared_type
        this.defaultValue = default_value
        this.isVariadic = false
    }

    describe(): string {
        return "parameter"
    }
}

export class TypeParameterNode extends AstNode {
    var name: string = ""
    /* where T: SomeInterface 的约束名；无约束为空串 */
    var constraintName: string = ""

    init(location: SourceLocation, name: string, constraint_name: string) {
        super(location)
        this.name = name
        this.constraintName = constraint_name
    }

    describe(): string {
        return "type_parameter"
    }
}

export class FunctionDeclNode extends DeclNode {
    var typeParameters: Vector<TypeParameterNode> = []
    var parameters: Vector<ParameterNode> = []
    var returnType: TypeRefNode
    /* 多返回值：`: (T1, T2)` 的第 2..n 个类型也记在这里（returnType 是第 1 个）。
     * 只有多返回值时才非空。 */
    var extraReturnTypes: Vector<TypeRefNode> = []
    var body: BlockStmt
    var isExtern: bool = false
    /* extern "C" 的 ABI 名；普通 extern 为空串 */
    var externAbi: string = ""
    var isInline: bool = false

    init(location: SourceLocation, name: string) {
        super(location, name)
        this.typeParameters = []
        this.parameters = []
        this.returnType = nil
        this.extraReturnTypes = []
        this.body = nil
        this.isExtern = false
        this.externAbi = ""
        this.isInline = false
    }

    describe(): string {
        return "function"
    }
}

export class MethodDeclNode extends FunctionDeclNode {
    var isStatic: bool = false
    var isOverride: bool = false
    var accessorKind: int = AccessorKind.AkNone
    var isConstructor: bool = false
    var isDestructor: bool = false
    /* 所属类名（语义阶段用于生成符号、检查 override） */
    var ownerClassName: string = ""

    init(location: SourceLocation, name: string) {
        super(location, name)
        this.isStatic = false
        this.isOverride = false
        this.accessorKind = AccessorKind.AkNone
        this.isConstructor = false
        this.isDestructor = false
        this.ownerClassName = ""
    }

    describe(): string {
        return "method"
    }
}

export class FieldDeclNode extends DeclNode {
    var declaredType: TypeRefNode
    var initializer: ExprNode
    var isWeak: bool = false
    var isStatic: bool = false

    init(location: SourceLocation, name: string, declared_type: TypeRefNode, initializer: ExprNode) {
        super(location, name)
        this.declaredType = declared_type
        this.initializer = initializer
        this.isWeak = false
        this.isStatic = false
    }

    describe(): string {
        return "field"
    }
}

export class ClassDeclNode extends DeclNode {
    var typeParameters: Vector<TypeParameterNode> = []
    /* 父类名；无显式父类为空串（隐式 Object） */
    var baseTypeName: string = ""
    var interfaceNames: Vector<string> = []
    var fields: Vector<FieldDeclNode> = []
    var methods: Vector<MethodDeclNode> = []
    var isStruct: bool = false

    init(location: SourceLocation, name: string) {
        super(location, name)
        this.typeParameters = []
        this.baseTypeName = ""
        this.interfaceNames = []
        this.fields = []
        this.methods = []
        this.isStruct = false
    }

    describe(): string {
        return "class"
    }
}

/* 接口方法签名（无方法体）。 */
export class InterfaceMethodNode extends AstNode {
    var name: string = ""
    var parameters: Vector<ParameterNode> = []
    var returnType: TypeRefNode

    init(location: SourceLocation, name: string) {
        super(location)
        this.name = name
        this.parameters = []
        this.returnType = nil
    }

    describe(): string {
        return "interface_method"
    }
}

export class InterfaceDeclNode extends DeclNode {
    var methods: Vector<InterfaceMethodNode> = []
    /* interface A extends B, C 的父接口名；语义阶段合并方法集 */
    var baseInterfaceNames: Vector<string> = []

    init(location: SourceLocation, name: string) {
        super(location, name)
        this.methods = []
        this.baseInterfaceNames = []
    }

    describe(): string {
        return "interface"
    }
}

export class EnumMemberNode extends AstNode {
    var name: string = ""
    var value: int = 0
    var hasExplicitValue: bool = false

    init(location: SourceLocation, name: string, value: int, has_explicit_value: bool) {
        super(location)
        this.name = name
        this.value = value
        this.hasExplicitValue = has_explicit_value
    }

    describe(): string {
        return "enum_member"
    }
}

export class EnumDeclNode extends DeclNode {
    var members: Vector<EnumMemberNode> = []

    init(location: SourceLocation, name: string) {
        super(location, name)
        this.members = []
    }

    describe(): string {
        return "enum"
    }
}

export class AliasDeclNode extends DeclNode {
    var targetType: TypeRefNode

    init(location: SourceLocation, name: string, target_type: TypeRefNode) {
        super(location, name)
        this.targetType = target_type
    }

    describe(): string {
        return "alias"
    }
}

export class GlobalVarDeclNode extends DeclNode {
    var declaredType: TypeRefNode
    var initializer: ExprNode
    var isMutable: bool = true
    var isWeak: bool = false

    init(location: SourceLocation, name: string, declared_type: TypeRefNode, initializer: ExprNode) {
        super(location, name)
        this.declaredType = declared_type
        this.initializer = initializer
        this.isMutable = true
        this.isWeak = false
    }

    describe(): string {
        return "global_var"
    }
}

export class ImportDeclNode extends DeclNode {
    var modulePath: string = ""
    /* import "fs" as fs2 的别名；整包导入为空串（模块名取路径末段）。
     * 字段名不能叫 alias —— alias 是语言关键字。 */
    var moduleAlias: string = ""
    /* 分组导入 import "fs" { exists, read_text as readText }：
     * members 是包里的原名，memberAliases 是本文件里使用的名字（同名即原名）。 */
    var members: Vector<string> = []
    var memberAliases: Vector<string> = []

    init(location: SourceLocation, module_path: string, module_alias: string) {
        super(location, module_path)
        this.modulePath = module_path
        this.moduleAlias = module_alias
        this.members = []
        this.memberAliases = []
    }

    describe(): string {
        return "import"
    }
}

export class TestDeclNode extends DeclNode {
    var description: string = ""
    var body: BlockStmt

    init(location: SourceLocation, description: string, body: BlockStmt) {
        super(location, description)
        this.description = description
        this.body = body
    }

    describe(): string {
        return "test"
    }
}

/* 一个编译单元（一个源文件解析结果）或合并后的整个程序。 */
export class ProgramDeclNode extends AstNode {
    var declarations: Vector<DeclNode> = []
    /* 参与本次编译的源文件（诊断里用于"未找到入口"等全局错误定位） */
    var sourcePath: string = ""

    init(location: SourceLocation, source_path: string) {
        super(location)
        this.declarations = []
        this.sourcePath = source_path
    }

    describe(): string {
        return "program"
    }
}
