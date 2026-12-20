// ============================================================================
// YI 运行时 —— 对象布局与标签常量
//
// enum 成员是编译期整数常量（零运行时开销）。所有内置类型共用同一套对象头：
//   kind 24 / len 32 / cap 40 / data 48 / aux 56 / aux2 64
//
// 三套"标签"语义不同，命名上明确区分，避免同一个数字表示三种东西：
//   RtTag      装箱值 tag（16 字节箱：nil/bool/int/uint/float/ref）
//   RtMetaTag  @meta 元数据字段标签（int/uint/float/bool/string/array/map/set/object/any）
//   RtKind     运行时对象 kind（string/vector/map/set/buffer/file/error/event/array）
// ============================================================================

/* 运行时对象 kind（对象头 +0 位置的 24 偏移处） */
export enum RtKind: int {
    String = 1,
    Vector = 2,
    Map = 3,
    Set = 4,
    Buffer = 5,
    File = 7,
    Error = 8,
    Event = 9,
    Array = 10
}

/* 对象字段偏移（Flags 是对象头里由创建方写入的"内置 kind"标记） */
export enum RtOff: int {
    Flags = 16,
    Kind = 24,
    Len = 32,
    Cap = 40,
    Data = 48,
    Aux = 56,
    Aux2 = 64
}

/* 16 字节装箱值的 tag */
export enum RtTag: int {
    Nil = 0,
    Bool = 1,
    Int = 2,
    Uint = 3,
    Float = 4,
    Ref = 5
}

/* @meta 字段标签（与 modules/reflect/meta.y 的 tagName 一致） */
export enum RtMetaTag: int {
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
