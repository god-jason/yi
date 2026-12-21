// ============================================================================
// YI 运行时（YI 语言实现）—— 装箱值
//
// 16 字节装箱值 {tag, payload} 的读写与复制；nil 箱是全局共享常量。
// tag：0 nil、1 bool、2 int、3 uint、4 float、5 ref
// ============================================================================

/* ---------------------------------------------------------------- 装箱 */

export function rt_box_tag(b: int): int {
    return rt_mem_load(b, 0)
}

export function rt_box_val(b: int): int {
    return rt_mem_load(b, 8)
}

export function rt_box_set(b: int, tag: int, v: int): void {
    rt_mem_store(b, 0, tag)
    rt_mem_store(b, 8, v)
}

export function rt_box_copy(dst: int, src: int): void {
    rt_mem_store(dst, 0, rt_mem_load(src, 0))
    rt_mem_store(dst, 8, rt_mem_load(src, 8))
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

/* 装箱值转字符串：按标签分派（泛型值拼接/打印用） */
export function rt_box_text(b: int): int {
    if b == 0 {
        return ""
    }
    var tag = rt_mem_load(b, 0)
    var v = rt_mem_load(b, 8)
    if tag == 5 {
        return v
    }
    if tag == 0 {
        return "nil"
    }
    if tag == 1 {
        return String.fromBool(v != 0)
    }
    if tag == 4 {
        return String.fromFloat(rt_mem_bits_f64(v))
    }
    return String.fromInt(v)
}

/* 把字符串打包成 16 字节装箱值（运行时内部往泛型容器里放字符串用） */
export function rt_box_str(s: int): int {
    var b = rt_alloc(16)
    rt_mem_store(b, 0, 5)
    rt_mem_store(b, 8, s)
    return b
}

