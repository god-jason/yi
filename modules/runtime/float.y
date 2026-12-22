// ============================================================================
// YI 基础库（runtime）—— 浮点族的类视图 Float
//
// 适用类型：float / float32 / float64 / double（槽内是双精度，float32 读写时
// 由编译器做 32/64 位转换）。原始值不是对象：本类只提供**编译期绑定**的
// 静态方法，`f.toString()` 直接翻译成 Float.toString(v)。
// ============================================================================

export class Float {
    /* 最短往返文本（与 print 的浮点格式一致） */
    static toString(v: float): string {
        return (string)v
    }

    /* 截断取整 */
    static toInt(v: float): int {
        return (int)v
    }
}
