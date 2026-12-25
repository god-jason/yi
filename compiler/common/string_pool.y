// ============================================================================
// compiler / common —— 字符串驻留池
//
// 为什么需要：
//   编译器里标识符重复率极高（同一个类型名、字段名在源码中出现成百上千次）。
//   词法阶段每切一个标识符就 substring 一次会产生大量内容相同的字符串对象。
//   驻留池把"文本 → 整数 id"映射一次，Token/AST/MIR 只保存 id：
//   * 大幅降低堆上重复字符串的数量（内存占用）；
//   * 类型检查、符号查找时比较 id 即可（O(1)，比内容比较更快）；
//   * id 在整个编译单元内稳定，可用于生成确定性的符号名。
//
// 释放：编译单元结束后调用 clear()，池内字符串与索引一起归还。
// ============================================================================

export class StringPool {
    /* id → 文本；id 从 0 开始递增 */
    var texts: Vector<string> = []
    /* 文本 → id，用于去重 */
    var ids: Map<string, int> = new Map<string, int>()

    init() {
        this.texts = []
        this.ids = new Map<string, int>()
    }

    /* 驻留一个文本，返回其稳定 id。空串也走统一路径（id 0 很可能是空串）。 */
    intern(text: string): int {
        if this.ids.has(text) {
            return this.ids[text]
        }
        var id = this.texts.length
        this.texts.push(text)
        this.ids.set(text, id)
        return id
    }

    /* 取回文本；越界返回空串而不是崩溃（健壮性优先）。 */
    text(id: int): string {
        if id < 0 || id >= this.texts.length {
            return ""
        }
        return this.texts[id]
    }

    has(text: string): bool {
        return this.ids.has(text)
    }

    lookup(text: string): int {
        if this.ids.has(text) {
            return this.ids[text]
        }
        return -1
    }

    size(): int {
        return this.texts.length
    }

    clear() {
        /* 语义/解析阶段结束后词表不再需要，releaseAll 才会真正放掉这些字符串 */
        this.texts.releaseAll()
        this.ids.releaseAll()
    }
}
