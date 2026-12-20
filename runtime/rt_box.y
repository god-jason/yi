// ============================================================================
// YI 运行时（YI 语言实现）—— 装箱值
//
// 16 字节装箱值 {tag, payload} 的读写与复制；nil 箱是全局共享常量。
// tag：0 nil、1 bool、2 int、3 uint、4 float、5 ref
// ============================================================================

/* ---------------------------------------------------------------- 装箱 */

export function rt_box_tag(b: int): int {
    return Memory.load(b, 0)
}

export function rt_box_val(b: int): int {
    return Memory.load(b, 8)
}

export function rt_box_set(b: int, tag: int, v: int): void {
    Memory.store(b, 0, tag)
    Memory.store(b, 8, v)
}

export function rt_box_copy(dst: int, src: int): void {
    Memory.store(dst, 0, Memory.load(src, 0))
    Memory.store(dst, 8, Memory.load(src, 8))
}

export function rt_nil_box(): int {
    if g_nilbox == 0 {
        g_nilbox = rt_alloc(16)
        rt_box_set(g_nilbox, RtTag.Nil, 0)
    }
    return g_nilbox
}

/* 静态类型未知（any）时的装箱：按堆区间判断是否为对象指针 */
export function rt_box_auto(box: int, payload: int): void {
    if payload == 0 {
        rt_box_set(box, RtTag.Nil, 0)
        return
    }
    if payload >= g_heap_lo && payload < g_heap_hi && (payload - (payload / 8) * 8) == 0 {
        rt_box_set(box, RtTag.Ref, payload)
        return
    }
    rt_box_set(box, RtTag.Int, payload)
}

