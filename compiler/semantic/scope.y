// ============================================================================
// compiler / semantic —— 作用域链
//
// 每个 Scope 是一层名字表：
//   文件级 → 类级（方法内部）→ 函数级 → 块级（可嵌套）
//
// 约定：
//   * define 返回 false 表示同名冲突；函数重载是例外，会合并到同一函数组的
//     overloads 列表里（查找返回函数组，调用点按实参挑具体重载）；
//   * lookup 沿 parent 向上查找，天然实现"内层遮蔽外层"；
//   * 不保存 AST 引用，离开作用域即可整体回收。
// ============================================================================

export class Scope {
    var parent: Scope
    var symbols: Map<string, Symbol> = new Map<string, Symbol>()
    /* 作用域深度：0 = 文件级，之后每进一层块 +1 */
    var depth: int = 0
    /* 该作用域是否属于循环体（break/continue 合法性检查用） */
    var isLoopBody: bool = false

    init(parent: Scope, depth: int) {
        this.parent = parent
        this.depth = depth
        this.symbols = new Map<string, Symbol>()
        this.isLoopBody = false
    }

    /* 定义名字；函数重载合并，其余同名返回 false。 */
    define(symbol: Symbol): bool {
        if this.symbols.has(symbol.name) {
            var existing = this.symbols[symbol.name]
            if existing.isFunction() && symbol.isFunction() {
                if existing.overloads.length == 0 {
                    existing.overloads.push(existing)
                }
                existing.overloads.push(symbol)
                return true
            }
            return false
        }
        this.symbols.set(symbol.name, symbol)
        return true
    }

    /* 仅在本层查找（不向上）。 */
    lookupLocal(name: string): Symbol {
        if this.symbols.has(name) {
            return this.symbols[name]
        }
        return nil
    }

    hasLocal(name: string): bool {
        return this.symbols.has(name)
    }

    /* 沿作用域链查找。 */
    lookup(name: string): Symbol {
        var scope = this
        while scope != nil {
            if scope.symbols.has(name) {
                return scope.symbols[name]
            }
            scope = scope.parent
        }
        return nil
    }

    /* 最近的外层循环体（用于校验 break/continue）。 */
    enclosingLoop(): Scope {
        var scope = this
        while scope != nil {
            if scope.isLoopBody {
                return scope
            }
            scope = scope.parent
        }
        return nil
    }

    symbolCount(): int {
        return this.symbols.size()
    }

    clear() {
        /* 语义阶段收尾：本作用域持有的符号引用要真正放掉（clear 不减计数） */
        this.symbols.releaseAll()
        this.parent = nil
    }
}
