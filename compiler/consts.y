// ============================================================================
// YI 编译器 —— 编译期常量
//
// enum 成员就是编译期整数常量（零运行时开销），集中定义"装箱标签"与
// "对象字段偏移"，避免同一数字在 sema / codegen / opt 中各写一份造成漂移。
//
// 约定来源：runtime/core.y 的 RtObj 布局（24 字节对象头 kind@24 len@32
// cap@40 data@48）与 16 字节装箱值 {tag, payload}。
// ============================================================================

/* 16 字节装箱值的标签 */
enum BoxTag: int {
    Nil = 0,
    Bool = 1,
    Int = 2,
    Uint = 3,
    Float = 4,
    Ref = 5
}

/* 运行时对象字段偏移 */
enum Off: int {
    Kind = 24,
    Len = 32,
    Cap = 40,
    Data = 48,
    ESz = 56,
    ETag = 64
}

/* 符号前缀（汇编层的命名约定） */
enum SymPrefix: int {
    Func = 0,
    Type = 1,
    Method = 2,
    VTab = 3,
    Global = 4
}

/* 符号前缀 → 文本 */
function symPrefixText(which: int): string {
    if which == SymPrefix.Type {
        return "_YI_T_"
    }
    if which == SymPrefix.Method {
        return "_YI_M_"
    }
    if which == SymPrefix.VTab {
        return "_YI_VT_"
    }
    if which == SymPrefix.Global {
        return "_YI_G_"
    }
    return "_YI_F_"
}
