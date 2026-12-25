// ============================================================================
// compiler / frontend —— 语句 AST
//
// 覆盖：块、局部变量、表达式语句、if/else、while、C 风格 for、for-in、
//       switch、return/break/continue、throw、try/catch/finally、defer、
//       using、unsafe。
//
// 约定：
//   * if / while / for / foreach 的分支统一用 BlockStmt，避免"单语句省略花括号"
//     在语义与代码生成阶段各写一套；
//   * switch 的每个 case 保留自己的值列表与块，default 单独存放；
//   * defer / using 保留原始结构，由语义阶段登记到函数出口，MIR 阶段展开。
// ============================================================================

import "common" { SourceLocation }

export class BlockStmt extends StmtNode {
    var statements: Vector<StmtNode> = []

    init(location: SourceLocation) {
        super(location)
        this.statements = []
    }

    describe(): string {
        return "block"
    }
}

/* 局部变量声明：var / let / const，可选 weak（非拥有引用）。 */
export class VarDeclStmt extends StmtNode {
    var name: string = ""
    var declaredType: TypeRefNode
    var initializer: ExprNode
    var isMutable: bool = true
    var isWeak: bool = false

    init(location: SourceLocation, name: string, declared_type: TypeRefNode, initializer: ExprNode) {
        super(location)
        this.name = name
        this.declaredType = declared_type
        this.initializer = initializer
        this.isMutable = true
        this.isWeak = false
    }

    describe(): string {
        return "var_decl"
    }
}

export class ExprStmt extends StmtNode {
    var expression: ExprNode

    init(location: SourceLocation, expression: ExprNode) {
        super(location)
        this.expression = expression
    }

    describe(): string {
        return "expr_stmt"
    }
}

/* 多变量绑定：var a, b = f()（接收多返回值）。
 * 语义阶段按"隐藏返回缓冲的第 i 个槽"绑定，语法层只保留名字列表、可选类型
 * 列表与初始化表达式。解构语法（var (a, b) = ...）已删除。 */
export class TupleVarDeclStmt extends StmtNode {
    var names: Vector<string> = []
    /* 与 names 平行；没有显式类型的位置是 nil */
    var nameTypes: Vector<TypeRefNode> = []
    var initializer: ExprNode

    init(location: SourceLocation, initializer: ExprNode) {
        super(location)
        this.names = []
        this.nameTypes = []
        this.initializer = initializer
    }

    describe(): string {
        return "multi_var_decl"
    }
}

export class IfStmt extends StmtNode {
    var condition: ExprNode
    var thenBranch: BlockStmt
    /* 可能是 IfStmt（else if）或 BlockStmt（else），也可能为 nil */
    var elseBranch: StmtNode

    init(location: SourceLocation, condition: ExprNode, then_branch: BlockStmt, else_branch: StmtNode) {
        super(location)
        this.condition = condition
        this.thenBranch = then_branch
        this.elseBranch = else_branch
    }

    describe(): string {
        return "if"
    }
}

export class WhileStmt extends StmtNode {
    var condition: ExprNode
    var body: BlockStmt

    init(location: SourceLocation, condition: ExprNode, body: BlockStmt) {
        super(location)
        this.condition = condition
        this.body = body
    }

    describe(): string {
        return "while"
    }
}

/* C 风格 for：for init; cond; update { body }
 * 三个部分都可以为空（例如 for ;;）。 */
export class ForStmt extends StmtNode {
    var initializer: StmtNode
    var condition: ExprNode
    var update: ExprNode
    var body: BlockStmt

    init(location: SourceLocation, initializer: StmtNode, condition: ExprNode,
         update: ExprNode, body: BlockStmt) {
        super(location)
        this.initializer = initializer
        this.condition = condition
        this.update = update
        this.body = body
    }

    describe(): string {
        return "for"
    }
}

/* for x in xs / for k, v in map */
export class ForeachStmt extends StmtNode {
    var keyName: string = ""
    var valueName: string = ""
    var iterable: ExprNode
    var body: BlockStmt

    init(location: SourceLocation, key_name: string, value_name: string,
         iterable: ExprNode, body: BlockStmt) {
        super(location)
        this.keyName = key_name
        this.valueName = value_name
        this.iterable = iterable
        this.body = body
    }

    describe(): string {
        return "foreach"
    }
}

export class SwitchCaseNode extends AstNode {
    var values: Vector<ExprNode> = []
    var body: BlockStmt

    init(location: SourceLocation, body: BlockStmt) {
        super(location)
        this.values = []
        this.body = body
    }

    describe(): string {
        return "case"
    }
}

export class SwitchStmt extends StmtNode {
    var subject: ExprNode
    var cases: Vector<SwitchCaseNode> = []
    var defaultBody: BlockStmt

    init(location: SourceLocation, subject: ExprNode, default_body: BlockStmt) {
        super(location)
        this.subject = subject
        this.cases = []
        this.defaultBody = default_body
    }

    describe(): string {
        return "switch"
    }
}

export class ReturnStmt extends StmtNode {
    var value: ExprNode
    /* 多返回值：return a, b ... （value 恒等于 values[0]，单返回值时 values 长度为 1） */
    var values: Vector<ExprNode> = []

    init(location: SourceLocation, value: ExprNode) {
        super(location)
        this.value = value
        this.values = []
    }

    describe(): string {
        return "return"
    }
}

export class BreakStmt extends StmtNode {
    init(location: SourceLocation) {
        super(location)
    }

    describe(): string {
        return "break"
    }
}

export class ContinueStmt extends StmtNode {
    init(location: SourceLocation) {
        super(location)
    }

    describe(): string {
        return "continue"
    }
}

export class ThrowStmt extends StmtNode {
    var value: ExprNode

    init(location: SourceLocation, value: ExprNode) {
        super(location)
        this.value = value
    }

    describe(): string {
        return "throw"
    }
}

export class CatchClauseNode extends AstNode {
    var errorType: TypeRefNode
    var variableName: string = ""
    var body: BlockStmt

    init(location: SourceLocation, error_type: TypeRefNode, variable_name: string, body: BlockStmt) {
        super(location)
        this.errorType = error_type
        this.variableName = variable_name
        this.body = body
    }

    describe(): string {
        return "catch"
    }
}

export class TryStmt extends StmtNode {
    var tryBody: BlockStmt
    var catches: Vector<CatchClauseNode> = []
    var finallyBody: BlockStmt

    init(location: SourceLocation, try_body: BlockStmt, finally_body: BlockStmt) {
        super(location)
        this.tryBody = try_body
        this.catches = []
        this.finallyBody = finally_body
    }

    describe(): string {
        return "try"
    }
}

/* defer 语句：函数出口逆序执行；body 可以是单语句或块。 */
export class DeferStmt extends StmtNode {
    var body: StmtNode

    init(location: SourceLocation, body: StmtNode) {
        super(location)
        this.body = body
    }

    describe(): string {
        return "defer"
    }
}

/* using 语句：绑定一个资源变量，块结束时调用 dispose()（其次 close()）。 */
export class UsingStmt extends StmtNode {
    var declaration: VarDeclStmt
    var body: BlockStmt

    init(location: SourceLocation, declaration: VarDeclStmt, body: BlockStmt) {
        super(location)
        this.declaration = declaration
        this.body = body
    }

    describe(): string {
        return "using"
    }
}

/* unsafe：语法保留，当前不做额外检查，只是把块原样包起来。 */
export class UnsafeStmt extends StmtNode {
    var body: BlockStmt

    init(location: SourceLocation, body: BlockStmt) {
        super(location)
        this.body = body
    }

    describe(): string {
        return "unsafe"
    }
}
