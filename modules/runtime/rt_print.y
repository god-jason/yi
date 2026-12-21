// ============================================================================
// YI 运行时（YI 语言实现）—— 打印
//
// 值格式化输出：字符串/整数/浮点/容器/对象（带深度限制，避免环导致死循环）。
// ============================================================================

/* ---------------------------------------------------------------- 打印 */

/* 换行字节缓冲区（首次使用时建，走平台内存：不参与 ARC 记账） */
var g_nl_buf: int = 0

export function rt_print_str(s: int): void {
    rt_write_out(s)
}

/* 打印 C 字符串（运行时内部用） */
export function rt_print_cstr(p: int): void {
    rt_write(-11, p, rt_strlen(p))
}

export function rt_print_nl(): void {
    if g_nl_buf == 0 {
        g_nl_buf = rt_plat_alloc(1)
        rt_mem_store8(g_nl_buf, 0, 10)
    }
    rt_write(-11, g_nl_buf, 1)
}

export function rt_print_value(box: int): void {
    rt_print_value_d(box, 0)
}

export function rt_print_value_d(box: int, depth: int): void {
    if box == 0 {
        rt_write_out("nil")
        return
    }
    var tag = rt_mem_load(box, 0)
    var v = rt_mem_load(box, 8)
    if tag == RtTag.Nil {
        rt_write_out("nil")
        return
    }
    if tag == RtTag.Bool {
        if v != 0 {
            rt_write_out("true")
        } else {
            rt_write_out("false")
        }
        return
    }
    if tag == RtTag.Int || tag == RtTag.Uint {
        var si = String.fromInt(v)
        rt_print_str(si)
        rt_release(si)
        return
    }
    if tag == RtTag.Float {
        var d = rt_mem_bits_f64(v)
        var sf = String.fromFloat(d)
        rt_print_str(sf)
        rt_release(sf)
        return
    }
    if v == 0 {
        rt_write_out("nil")
        return
    }
    var kind = rt_mem_load(v, 24)
    if kind == RtKind.String {
        rt_print_str(v)
        return
    }
    if kind == RtKind.Vector {
        rt_write_out("[")
        var n = rt_mem_load(v, 32)
        var d2 = rt_mem_load(v, 48)
        var i = 0
        while i < n {
            if i > 0 {
                rt_write_out(", ")
            }
            rt_print_value_d(d2 + i * 16, depth + 1)
            i += 1
        }
        rt_write_out("]")
        return
    }
    if kind == RtKind.Map {
        rt_write_out("{")
        var c3 = rt_mem_load(v, 40)
        var d3 = rt_mem_load(v, 48)
        var first = 1
        var i3 = 0
        while i3 < c3 {
            if rt_mem_load(d3, i3 * 32) != -1 {
                if first == 0 {
                    rt_write_out(", ")
                }
                first = 0
                rt_print_value_d(d3 + i3 * 32, depth + 1)
                rt_write_out(": ")
                rt_print_value_d(d3 + i3 * 32 + 16, depth + 1)
            }
            i3 += 1
        }
        rt_write_out("}")
        return
    }
    if kind == RtKind.Set {
        rt_write_out("Set{")
        var c4 = rt_mem_load(v, 40)
        var d4 = rt_mem_load(v, 48)
        var first4 = 1
        var i4 = 0
        while i4 < c4 {
            if rt_mem_load(d4, i4 * 32) != -1 {
                if first4 == 0 {
                    rt_write_out(", ")
                }
                first4 = 0
                rt_print_value_d(d4 + i4 * 32, depth + 1)
            }
            i4 += 1
        }
        rt_write_out("}")
        return
    }
    if kind == RtKind.Buffer {
        rt_write_out("<Buffer len=")
        rt_print_str(String.fromInt(rt_mem_load(v, 32)))
        rt_write_out(">")
        return
    }
    if kind == RtKind.File {
        rt_write_out("<File>")
        return
    }
    if kind == RtKind.Error {
        var nm = rt_mem_load(v, 56)
        if nm != 0 {
            rt_print_cstr(nm)
        } else {
            rt_write_out("Error")
        }
        var msg = rt_mem_load(v, 32)
        if msg != 0 {
            rt_write_out("(")
            rt_print_str(msg)
            rt_write_out(")")
        }
        return
    }
    if kind == RtKind.Event {
        rt_write_out("<Event>")
        return
    }
    var tn = rt_type_name(v)
    rt_write_out("<")
    if tn != 0 {
        rt_print_cstr(tn)
    } else {
        rt_write_out("object")
    }
    rt_write_out(">")
}

