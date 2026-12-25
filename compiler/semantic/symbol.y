// ============================================================================
// compiler / semantic —— 符号
//
// Symbol 表达"一个名字在某个位置代表什么"：
//   局部变量 / 形参 / 字段 / 函数 / 方法 / 类 / 全局 / 别名 / 枚举成员 / 类型参数 / import
//
// 关键设计：
//   * 重载用 overloads 列表挂在同一个 Symbol 上，查找返回"函数组"，调用点再按实参挑；
//   * ownerClass 用于成员解析与 private 可见性检查；
//   * slot 由后续阶段填写（局部变量帧偏移 / 形参序号），语义阶段只占位；
//   * 不持有 AST 的父指针，避免引用环。
// ============================================================================

import "frontend" { AstNode, ExprNode, Visibility }

export enum SymbolKind: int {
    SkLocal = 0,
    SkParameter = 1,
    SkField = 2,
    SkFunction = 3,
    SkMethod = 4,
    SkClass = 5,
    SkGlobal = 6,
    SkAlias = 7,
    SkEnumMember = 8,
    SkTypeParameter = 9,
    SkModule = 10
}

export class Symbol {
    var name: string = ""
    var kind: int = SymbolKind.SkLocal
    var type: TypeInfo
    var ownerClass: ClassInfo
    var declaration: AstNode
    var isMutable: bool = false
    var isExported: bool = false
    var isPrivate: bool = false
    /* 访问控制级别：public / protected（包内）/ private（当前文件） */
    var visibility: int = Visibility.VtPublic
    var isWeak: bool = false
    var isVariadic: bool = false
    /* 声明所在包（跨包可见性检查） */
    var packageName: string = ""
    /* 声明所在源文件（private 可见性检查） */
    var sourcePath: string = ""
    /* 参数序号 / 局部变量编号：语义阶段只占位，MIR 阶段重新分配 */
    var slot: int = -1
    /* 重载列表：只有函数/方法会用到 */
    var overloads: Vector<Symbol> = []
    /* 形参默认值表达式（调用点补齐） */
    var defaultValue: ExprNode
    /* 包限定名：pkg.name（用于生成全局符号） */
    var qualifiedName: string = ""
    /* 该符号在 MIR 中的虚拟寄存器编号（由 MirBuilder 填写；-1 表示不是局部量） */
    var mirRegister: int = -1

    init(name: string, kind: int) {
        this.name = name
        this.kind = kind
        this.type = nil
        this.ownerClass = nil
        this.declaration = nil
        this.isMutable = false
        this.isExported = false
        this.isPrivate = false
        this.visibility = Visibility.VtPublic
        this.isWeak = false
        this.isVariadic = false
        this.packageName = ""
        this.sourcePath = ""
        this.slot = -1
        this.overloads = []
        this.defaultValue = nil
        this.qualifiedName = name
        this.mirRegister = -1
    }

    isFunction(): bool {
        return this.kind == SymbolKind.SkFunction || this.kind == SymbolKind.SkMethod
    }

    isTypeSymbol(): bool {
        return this.kind == SymbolKind.SkClass
    }

    isVariable(): bool {
        return this.kind == SymbolKind.SkLocal || this.kind == SymbolKind.SkParameter ||
               this.kind == SymbolKind.SkField || this.kind == SymbolKind.SkGlobal
    }

    /* 函数组里按实参个数粗筛候选（类型精确匹配在 call_resolver.y）。 */
    candidatesWithArity(argument_count: int): Vector<Symbol> {
        var out: Vector<Symbol> = []
        if this.overloads.length == 0 {
            out.push(this)
            return out
        }
        for candidate in this.overloads {
            var parameters = candidate.parameterTypes()
            var minimum = candidate.requiredParameterCount()
            var maximum = parameters.length
            if candidate.isVariadic {
                maximum = 1000000
            }
            if argument_count >= minimum && argument_count <= maximum {
                out.push(candidate)
            }
        }
        return out
    }

    parameterTypes(): Vector<TypeInfo> {
        if this.type == nil || !this.type.isFunction() {
            var empty: Vector<TypeInfo> = []
            return empty
        }
        return this.type.parameterTypes
    }

    /* 必填参数个数 = 总参数 - 带默认值的参数（可变参数不计入必填）。 */
    requiredParameterCount(): int {
        var required = 0
        var parameters = this.parameterTypes()
        var index = 0
        while index < parameters.length {
            if this.isVariadic && index == parameters.length - 1 {
                break
            }
            required += 1
            index += 1
        }
        /* 默认值信息保存在声明节点上：这里用更保守的方式，要求全部参数（除可变参数） */
        return required
    }

    describe(): string {
        var type_text = "<unknown>"
        if this.type != nil {
            type_text = this.type.describe()
        }
        return this.name + ": " + type_text
    }
}
