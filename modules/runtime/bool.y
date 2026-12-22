// ============================================================================
// YI 基础库（runtime）—— bool 的类视图 Boolean
//
// 语言层的 bool 是 1 字节原始值，不是对象：本类只提供**编译期绑定**的静态
// 方法。编译器把 `boolValue.toString()` 直接翻译成 Boolean.toString(v)，
// 不产生装箱对象、也没有运行期类型派发。
// ============================================================================

export class Boolean {
    /* true → "true"，false → "false" */
    static toString(v: bool): string {
        if v {
            return "true"
        }
        return "false"
    }

    /* true → 1，false → 0 */
    static toInt(v: bool): int {
        if v {
            return 1
        }
        return 0
    }
}
