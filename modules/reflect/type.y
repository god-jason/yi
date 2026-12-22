// ============================================================================
// YI 标准库 —— reflect/type：类型与标签（基础库，随程序自动并入）
//
// 编译期整数常量（enum 成员零运行时开销）、kind → 类型名、类型/接口判定。
// 所有内置类型共用同一套对象头：
//   flags 16 / kind 24 / len 32 / cap 40 / data 48 / aux 56 / aux2 64
//
// 三套"标签"语义不同，命名上明确区分，避免同一个数字表示三种东西：
//   Tag      装箱值 tag（16 字节箱：nil/bool/int/uint/float/ref）
//   MetaTag  @meta 元数据字段标签（int/uint/float/bool/string/array/map/set/object/any）
//   Kind     运行时对象 kind（string/vector/map/set/buffer/file/error/event/array）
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
    Aux2 = 64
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

/* @meta 字段标签（与 modules/reflect/meta.y 的 tagName 一致） */
export enum MetaTag: int {
    Int = 0,
    Uint = 1,
    Float = 2,
    Bool = 3,
    String = 4,
    Array = 5,
    Map = 6,
    Set = 7,
    Object = 8,
    Any = 9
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

/* ---------------------------------------------------------------- 类型判定 */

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

/* any 值的类型判定：any 变量里可能是裸数值也可能是对象指针，
 * 先用分配器标记判定"是不是对象块"，是才比较描述符。 */
export function rt_any_is_instance(v: int, desc: int): int {
    if v == 0 || !rt_is_obj(v) {
        return 0
    }
    return rt_is_instance(v, desc)
}

export function rt_any_is_iface(v: int, ifaceId: int): int {
    if v == 0 || !rt_is_obj(v) {
        return 0
    }
    if rt_itab(v, ifaceId) != 0 {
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
