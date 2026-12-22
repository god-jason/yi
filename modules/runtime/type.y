// ============================================================================
// YI 运行时 —— 类型常量与对象模型
//
// 反射模块已删除；这里只保留**对象模型本身需要**的最小集合：
//   Kind / Tag / Off  对象头与装箱值的布局常量（运行时各模块共用）
//   rt_kind_name      内置 kind → 类型名（诊断/泄漏报告用）
//   rt_itab           接口表查找（接口派发用）
//   rt_is_instance    is / as 的类型判定（沿类型描述符 parent 链）
//   rt_type_name      类型描述符里的名字（默认 toString 用）
//
// 没有 @meta、没有 JSON/YAML 编解码、没有运行期字段元数据。
// ============================================================================

/* 运行时对象 kind（对象头 +16 的 flags；创建方写入，rt_destroy 据此回收元素） */
export enum Kind: int {
    String = 1,
    Vector = 2,
    Map = 3,
    Set = 4,
    Buffer = 5,
    File = 7,
    Error = 8,
    Event = 9,
    Array = 10,
    /* 只用于泄漏报告分类：16 字节载荷装不下对象头（装箱值/字节缓冲） */
    Raw = 11
}

/* 对象字段偏移（Flags 是对象头里由创建方写入的"内置 kind"标记） */
export enum Off: int {
    Flags = 16,
    Kind = 24,
    Len = 32,
    Cap = 40,
    Data = 48,
    Aux = 56,
    Aux2 = 64,
    /* Vector / Array 的元素布局：Aux 槽放元素字节宽度，Aux2 槽放元素装箱标签 */
    ESz = 56,
    ETag = 64
}

/* 16 字节装箱值的 tag */
export enum Tag: int {
    Nil = 0,
    Bool = 1,
    Int = 2,
    Uint = 3,
    Float = 4,
    Ref = 5
}

/* 内置 kind → 类型名（泄漏报告 / 诊断用；用户类 flags=0 记为 Object） */
export function rt_kind_name(k: int): string {
    if k == Kind.String {
        return "String"
    }
    if k == Kind.Vector {
        return "Vector"
    }
    if k == Kind.Map {
        return "Map"
    }
    if k == Kind.Set {
        return "Set"
    }
    if k == Kind.Buffer {
        return "Buffer"
    }
    if k == Kind.File {
        return "File"
    }
    if k == Kind.Error {
        return "Error"
    }
    if k == Kind.Event {
        return "Event"
    }
    if k == Kind.Array {
        return "Array"
    }
    if k == Kind.Raw {
        return "Raw"
    }
    return "Object"
}

/* ---------------------------------------------------------------- 对象模型 */

/* 接口表查找：沿类型描述符的 parent 链找匹配的 iface id */
export function rt_itab(obj: int, ifaceId: int): int {
    if obj == 0 {
        return 0
    }
    var t = *((Ptr<int>)((int)obj + 0))
    while t != 0 {
        var cnt = *((Ptr<int>)((int)t + 40))
        var arr = *((Ptr<int>)((int)t + 48))
        var i = 0
        while i < cnt {
            if *((Ptr<int>)((int)arr + (i * 16))) == ifaceId {
                return *((Ptr<int>)((int)arr + (i * 16 + 8)))
            }
            i += 1
        }
        t = *((Ptr<int>)((int)t + 16))
    }
    return 0
}

/* 类型判定：对象描述符链上是否存在 desc（供 is / as 使用） */
export function rt_is_instance(obj: int, desc: int): int {
    if obj == 0 || desc == 0 {
        return 0
    }
    var t = *((Ptr<int>)((int)obj + 0))
    var n = 0
    while t != 0 && n < 512 {
        if t == desc {
            return 1
        }
        t = *((Ptr<int>)((int)t + 16))
        n += 1
    }
    return 0
}

/* 装箱值的类型判定（类型参数）：只看引用标签，数值/布尔一律不匹配，
 * 避免把数值载荷当对象指针解引用。 */
export function rt_box_is_instance(b: int, desc: int): int {
    if b == 0 {
        return 0
    }
    if *((Ptr<int>)((int)b + 0)) != Tag.Ref {
        return 0
    }
    return rt_is_instance(*((Ptr<int>)((int)b + 8)), desc)
}

/* 装箱值的接口判定（类型参数） */
export function rt_box_is_iface(b: int, ifaceId: int): int {
    if b == 0 {
        return 0
    }
    if *((Ptr<int>)((int)b + 0)) != Tag.Ref {
        return 0
    }
    var obj = *((Ptr<int>)((int)b + 8))
    if obj == 0 {
        return 0
    }
    if rt_itab(obj, ifaceId) != 0 {
        return 1
    }
    return 0
}

/* 对象头里的类型描述符名字（用户类打印用） */
export function rt_type_name(o: int): int {
    var t = *((Ptr<int>)((int)o + 0))
    if t == 0 {
        return 0
    }
    return *((Ptr<int>)((int)t + 32))
}
