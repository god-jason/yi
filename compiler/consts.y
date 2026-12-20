// ============================================================================
// YI 编译器 —— 编译期常量
//
// enum 成员就是编译期整数常量（零运行时开销），集中定义"装箱标签"与
// "对象字段偏移"，避免同一数字在 sema / codegen / opt 中各写一份造成漂移。
//
// 约定来源：modules/runtime/core.y 的 RtObj 布局（24 字节对象头 kind@24 len@32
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
    Flags = 16,
    Kind = 24,
    Len = 32,
    Cap = 40,
    Data = 48,
    ESz = 56,
    ETag = 64
}

/* 对象头 flags（+16）里的"内置 kind"标记：创建方写入，运行时 rt_destroy
 * 据此决定是否归还 data 缓冲与元素。用户类保持 OkPlain（只回收对象块本身）。
 * 数值与 modules/runtime/layout.y 的 RtKind 一一对应。
 * 成员统一带 Ok 前缀：enum 成员名在全局可见，裸写 String/Vector 会遮蔽同名类。 */
enum ObjKind: int {
    OkPlain = 0,
    OkString = 1,
    OkVector = 2,
    OkMap = 3,
    OkSet = 4,
    OkBuffer = 5,
    OkError = 8,
    OkEvent = 9,
    OkArray = 10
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
