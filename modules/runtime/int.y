// ============================================================================
// YI 基础库（runtime）—— 整数族的类视图 Integer
//
// 适用类型：int / int8 / int16 / int32 / int64 / uint / uint8 / uint16 /
//           uint32 / uint64 / byte（一律按 64 位槽参与运算）。
// 它们是原始值而不是对象：本类只提供**编译期绑定**的静态方法，编译器把
// `intValue.toString()` 直接翻译成 Integer.toString(v)，没有装箱与派发。
// ============================================================================

export class Integer {
    /* 十进制文本 */
    static toString(v: int): string {
        return (string)v
    }

    /* 浮点视图 */
    static toFloat(v: int): float64 {
        return (float64)v
    }
}
