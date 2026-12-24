// ============================================================================
// compiler / frontend —— 表达式 AST
//
// 覆盖语言支持的表达式形式（与既有编译器一致）：
//   字面量（int/float64/string/char/bool/nil）、标识符、this/super
//   二元 / 一元 / 三元 / 赋值（含复合赋值）
//   调用（含命名实参）、对象创建、数组创建
//   成员访问、下标、强转、is / as、sizeof、取地址、解引用、前后缀自增
//   lambda、数组字面量、映射字面量、区间
//
// 每个类只声明自己需要的字段，避免万能节点的字段歧义。
// ============================================================================

class IntLiteralExpr extends ExprNode {
    var value: int = 0

    init(location: SourceLocation, value: int) {
        super(location)
        this.value = value
    }

    describe(): string {
        return "int_literal"
    }
}

class FloatLiteralExpr extends ExprNode {
    var value: float64 = 0.0

    init(location: SourceLocation, value: float64) {
        super(location)
        this.value = value
    }

    describe(): string {
        return "float_literal"
    }
}

class StringLiteralExpr extends ExprNode {
    var value: string = ""

    init(location: SourceLocation, value: string) {
        super(location)
        this.value = value
    }

    describe(): string {
        return "string_literal"
    }
}

class CharacterLiteralExpr extends ExprNode {
    var value: int = 0

    init(location: SourceLocation, value: int) {
        super(location)
        this.value = value
    }

    describe(): string {
        return "char_literal"
    }
}

class BoolLiteralExpr extends ExprNode {
    var value: bool = false

    init(location: SourceLocation, value: bool) {
        super(location)
        this.value = value
    }

    describe(): string {
        return "bool_literal"
    }
}

class NilLiteralExpr extends ExprNode {
    init(location: SourceLocation) {
        super(location)
    }

    describe(): string {
        return "nil_literal"
    }
}

class IdentifierExpr extends ExprNode {
    var name: string = ""

    init(location: SourceLocation, name: string) {
        super(location)
        this.name = name
    }

    describe(): string {
        return "identifier"
    }
}

class ThisExpr extends ExprNode {
    init(location: SourceLocation) {
        super(location)
    }

    describe(): string {
        return "this"
    }
}

class SuperExpr extends ExprNode {
    init(location: SourceLocation) {
        super(location)
    }

    describe(): string {
        return "super"
    }
}

class BinaryExpr extends ExprNode {
    var operatorText: string = ""
    var left: ExprNode
    var right: ExprNode

    init(location: SourceLocation, operator_text: string, left: ExprNode, right: ExprNode) {
        super(location)
        this.operatorText = operator_text
        this.left = left
        this.right = right
    }

    describe(): string {
        return "binary"
    }
}

class UnaryExpr extends ExprNode {
    var operatorText: string = ""
    var operand: ExprNode

    init(location: SourceLocation, operator_text: string, operand: ExprNode) {
        super(location)
        this.operatorText = operator_text
        this.operand = operand
    }

    describe(): string {
        return "unary"
    }
}

/* 前缀自增：++x / --x，结果语义单独区分（需要写回）。 */
class PrefixIncDecExpr extends ExprNode {
    var operatorText: string = ""
    var operand: ExprNode

    init(location: SourceLocation, operator_text: string, operand: ExprNode) {
        super(location)
        this.operatorText = operator_text
        this.operand = operand
    }

    describe(): string {
        return "prefix_incdec"
    }
}

/* 后缀自增：x++ / x--，返回旧值。 */
class PostfixIncDecExpr extends ExprNode {
    var operatorText: string = ""
    var operand: ExprNode

    init(location: SourceLocation, operator_text: string, operand: ExprNode) {
        super(location)
        this.operatorText = operator_text
        this.operand = operand
    }

    describe(): string {
        return "postfix_incdec"
    }
}

class TernaryExpr extends ExprNode {
    var condition: ExprNode
    var thenExpr: ExprNode
    var elseExpr: ExprNode

    init(location: SourceLocation, condition: ExprNode, then_expr: ExprNode, else_expr: ExprNode) {
        super(location)
        this.condition = condition
        this.thenExpr = then_expr
        this.elseExpr = else_expr
    }

    describe(): string {
        return "ternary"
    }
}

/* 赋值表达式：= += -= *= /= %= &= |= ^= <<= >>=
 * 赋值是表达式（可以出现在子表达式里），但目标必须是左值。 */
class AssignExpr extends ExprNode {
    var operatorText: string = ""
    var target: ExprNode
    var value: ExprNode

    init(location: SourceLocation, operator_text: string, target: ExprNode, value: ExprNode) {
        super(location)
        this.operatorText = operator_text
        this.target = target
        this.value = value
    }

    describe(): string {
        return "assign"
    }
}

/* 实参：支持命名实参 f(b: 3, a: 1)。name 为空表示位置实参。 */
class ArgumentNode extends AstNode {
    var name: string = ""
    var value: ExprNode

    init(location: SourceLocation, name: string, value: ExprNode) {
        super(location)
        this.name = name
        this.value = value
    }

    describe(): string {
        return "argument"
    }
}

class CallExpr extends ExprNode {
    var callee: ExprNode
    var arguments: Vector<ArgumentNode> = []

    init(location: SourceLocation, callee: ExprNode) {
        super(location)
        this.callee = callee
        this.arguments = []
    }

    describe(): string {
        return "call"
    }
}

/* new 表达式：统一承载对象创建与原生数组创建。
 *   new Point(1, 2)      → targetType 是 NamedTypeRef，arguments 是构造实参
 *   new int[16]          → targetType 是 ArrayTypeRef（fixedLength = 16）
 *   new int[](n)         → targetType 是 ArrayTypeRef（fixedLength = -1），arguments[0] 是长度
 * 由语义阶段按 targetType 的形状决定具体语义，避免在语法层分叉。 */
class NewExpr extends ExprNode {
    var targetType: TypeRefNode
    var arguments: Vector<ArgumentNode> = []

    init(location: SourceLocation, target_type: TypeRefNode) {
        super(location)
        this.targetType = target_type
        this.arguments = []
    }

    describe(): string {
        return "new"
    }
}

class MemberExpr extends ExprNode {
    var receiver: ExprNode
    var memberName: string = ""

    init(location: SourceLocation, receiver: ExprNode, member_name: string) {
        super(location)
        this.receiver = receiver
        this.memberName = member_name
    }

    describe(): string {
        return "member"
    }
}

class IndexExpr extends ExprNode {
    var receiver: ExprNode
    var index: ExprNode

    init(location: SourceLocation, receiver: ExprNode, index: ExprNode) {
        super(location)
        this.receiver = receiver
        this.index = index
    }

    describe(): string {
        return "index"
    }
}

/* 强制类型转换：(int)x / (Ptr<byte>)addr / (string)value */
class CastExpr extends ExprNode {
    var targetType: TypeRefNode
    var operand: ExprNode

    init(location: SourceLocation, target_type: TypeRefNode, operand: ExprNode) {
        super(location)
        this.targetType = target_type
        this.operand = operand
    }

    describe(): string {
        return "cast"
    }
}

class IsExpr extends ExprNode {
    var operand: ExprNode
    var targetType: TypeRefNode

    init(location: SourceLocation, operand: ExprNode, target_type: TypeRefNode) {
        super(location)
        this.operand = operand
        this.targetType = target_type
    }

    describe(): string {
        return "is"
    }
}

class AsExpr extends ExprNode {
    var operand: ExprNode
    var targetType: TypeRefNode

    init(location: SourceLocation, operand: ExprNode, target_type: TypeRefNode) {
        super(location)
        this.operand = operand
        this.targetType = target_type
    }

    describe(): string {
        return "as"
    }
}

/* 函数类型字面量：function(a: int): int { ... } 与 => 简写。
 * 参数在语法阶段复用 ParameterNode（见 ast_decl.y）。 */
class LambdaExpr extends ExprNode {
    var parameters: Vector<ParameterNode> = []
    var returnType: TypeRefNode
    var body: StmtNode

    init(location: SourceLocation, return_type: TypeRefNode, body: StmtNode) {
        super(location)
        this.parameters = []
        this.returnType = return_type
        this.body = body
    }

    describe(): string {
        return "lambda"
    }
}

class ArrayLiteralExpr extends ExprNode {
    var elements: Vector<ExprNode> = []

    init(location: SourceLocation) {
        super(location)
        this.elements = []
    }

    describe(): string {
        return "array_literal"
    }
}

/* 映射字面量的一个键值对。 */
class MapEntryNode extends AstNode {
    var key: ExprNode
    var value: ExprNode

    init(location: SourceLocation, key: ExprNode, value: ExprNode) {
        super(location)
        this.key = key
        this.value = value
    }

    describe(): string {
        return "map_entry"
    }
}

class MapLiteralExpr extends ExprNode {
    var entries: Vector<MapEntryNode> = []

    init(location: SourceLocation) {
        super(location)
        this.entries = []
    }

    describe(): string {
        return "map_literal"
    }
}

/* 结构体字面量：Vec3 { x: 1.0, y: 2.0 }。字段名必须存在且不重复，顺序任意，
 * 未列出的字段清零（见语言规范 8.3）。语法上靠 "标识符 { 标识符 :" 的形状识别，
 * 与普通语句块（if x { ... }）区分开。 */
class StructLiteralExpr extends ExprNode {
    var typeName: string = ""
    var fields: Vector<ArgumentNode> = []

    init(location: SourceLocation, type_name: string) {
        super(location)
        this.typeName = type_name
        this.fields = []
    }

    describe(): string {
        return "struct_literal"
    }
}

class SizeofExpr extends ExprNode {    var targetType: TypeRefNode

    init(location: SourceLocation, target_type: TypeRefNode) {
        super(location)
        this.targetType = target_type
    }

    describe(): string {
        return "sizeof"
    }
}

/* &x：取地址。仅对左值/可寻址对象有意义，由语义阶段检查。 */
class AddressOfExpr extends ExprNode {
    var operand: ExprNode

    init(location: SourceLocation, operand: ExprNode) {
        super(location)
        this.operand = operand
    }

    describe(): string {
        return "address_of"
    }
}

/* *p：解引用。 */
class DereferenceExpr extends ExprNode {
    var operand: ExprNode

    init(location: SourceLocation, operand: ExprNode) {
        super(location)
        this.operand = operand
    }

    describe(): string {
        return "dereference"
    }
}

/* 区间：0..10（左闭右开）/ 1..=10（闭区间）。 */
class RangeExpr extends ExprNode {
    var from: ExprNode
    var to: ExprNode
    var inclusive: bool = false

    init(location: SourceLocation, from: ExprNode, to: ExprNode, inclusive: bool) {
        super(location)
        this.from = from
        this.to = to
        this.inclusive = inclusive
    }

    describe(): string {
        return "range"
    }
}
