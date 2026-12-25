// ============================================================================
// compiler / frontend —— AST 基类与公共枚举
//
// 与上一代"单类万能节点"的区别：
//   旧实现所有节点共用一个 Node 类（34 个字段 + 字符串 kind + a/b/c/d 槽位），
//   字段含义随 kind 变化且无编译期检查，任何改动都靠人工保证两个 4500 行的大类同步。
//   新实现按语法类别拆成 Expression / Statement / Declaration / TypeRef 四个家族，
//   每个具体节点只声明自己真正拥有的字段，由编译器做类型检查。
//
// 语义信息放在哪：
//   AST 只承载"语法结构"，不塞类型/符号等语义结果。语义阶段用 Vector<TypeInfo>
//   按 nodeId 下标保存（nodeId 从 1 连续分配），这样：
//   * 前端零依赖语义层，分层干净；
//   * 不产生 AST ↔ 类型 ↔ 类信息之间的引用环，释放时 ARC 能真正回收整棵树；
//   * 查类型是 O(1) 数组下标，比 Map 查找快。
//
// 注意：nodeId 由全局计数器分配，因此前端解析是串行假设。并行发生在"编译单元"
// 与"后端函数级"，不在这里；这是与并发构建设计一致的取舍。
// ============================================================================

/* 可见性：顶层声明默认 private（跨包必须 export），类成员默认 public。 */
import "common" { SourceLocation }

export enum Visibility: int {
    VtPrivate = 0,
    VtProtected = 1,
    VtPublic = 2,
    VtExport = 3
}

/* 属性访问器种类：get x() / set x(v) 与普通方法区分开，语义阶段单独处理。 */
export enum AccessorKind: int {
    AkNone = 0,
    AkGetter = 1,
    AkSetter = 2
}

export var g_ast_node_counter: int = 0

export function next_ast_node_id(): int {
    g_ast_node_counter += 1
    return g_ast_node_counter
}

/* 每个编译单元开始前重置，保证 nodeId 连续、下标表紧凑。 */
export function reset_ast_node_ids() {
    g_ast_node_counter = 0
}

export class AstNode {
    var location: SourceLocation
    var nodeId: int = 0

    init(location: SourceLocation) {
        this.location = location
        this.nodeId = next_ast_node_id()
    }

    /* 调试/--emit=ast 使用的类别名（英文短名，避免控制台输出中文）。 */
    describe(): string {
        return "ast_node"
    }

    /* 形如 "int_literal@12:5"，用于树形打印。 */
    label(): string {
        if this.location == nil {
            return this.describe()
        }
        return this.describe() + "@" + (string)this.location.line + ":" + (string)this.location.column
    }

    line(): int {
        if this.location == nil {
            return 0
        }
        return this.location.line
    }
}

/* 表达式家族：所有表达式节点都有"求值结果"，但类型由语义层外置保存。 */
export class ExprNode extends AstNode {
    init(location: SourceLocation) {
        super(location)
    }

    describe(): string {
        return "expression"
    }
}

/* 语句家族：不产生值。 */
export class StmtNode extends AstNode {
    init(location: SourceLocation) {
        super(location)
    }

    describe(): string {
        return "statement"
    }
}

/* 声明家族：顶层声明与类成员声明。 */
export class DeclNode extends AstNode {
    var visibility: int = Visibility.VtPublic
    /* 声明名（匿名节点为空串） */
    var name: string = ""
    /* private 修饰：顶层只在本文件可见；成员只在本类可见 */
    var isPrivate: bool = false
    /* 注解（@meta 等）：语法阶段只收集名字，语义阶段按需解释 */
    var annotations: Vector<string> = []

    init(location: SourceLocation, name: string) {
        super(location)
        this.name = name
        this.visibility = Visibility.VtPublic
        this.isPrivate = false
        this.annotations = []
    }

    describe(): string {
        return "declaration"
    }
}

/* 类型引用节点：语法层面的类型写法，语义阶段解析成真正的类型。 */
export class TypeRefNode extends AstNode {
    init(location: SourceLocation) {
        super(location)
    }

    describe(): string {
        return "type_ref"
    }

    /* 渲染成源码风格文本，用于诊断消息。 */
    text(): string {
        return "<type>"
    }
}
