// ============================================================================
// YI 运行时 —— 打印
//
// 值格式化输出：字符串/整数/浮点/容器/对象（带深度限制，避免环导致死循环）。
// 对外入口（不带前缀）：
//   prints(s)       打印一个字符串（不加换行）
//   print_cstr(p)   打印 0 结尾的 C 字符串
//   print(...v)     打印一组 any 值（空格分隔，不加换行）
//   println(...v)   打印一组 any 值（空格分隔）+ 换行
// 编译器把语言层 print(...) 映射为 println(...)：实参装箱后打包成
// Vector<any> 一次传进来。
// ============================================================================

import "os"
import "reflect"
import "strconv"

/* ---------------------------------------------------------------- 打印 */

/* 换行字节缓冲区（首次使用时建，走平台内存：不参与 ARC 记账） */
var g_nl_buf: int = 0

/* 打印字符串（不加换行） */
export function prints(s: string): void {
    os.write_stdout(s)
}

/* 打印 C 字符串（运行时内部用） */
export function print_cstr(p: int): void {
    os.write(-11, p, strlen(p))
}

/* 输出一个换行 */
function print_newline(): void {
    if g_nl_buf == 0 {
        g_nl_buf = os.alloc(1)
        rt_mem_store8(g_nl_buf, 0, '\n')
    }
    os.write(-11, g_nl_buf, 1)
}

/* 打印一组 any 值（空格分隔，不加换行） */
export function print(...v: any): void {
    var i = 0
    while i < v.length {
        if i > 0 {
            os.write_stdout(" ")
        }
        print_depth(rt_mem_ptr(v[i]), 0)
        i += 1
    }
}

/* 打印一组 any 值（空格分隔）+ 换行 */
export function println(...v: any): void {
    var i = 0
    while i < v.length {
        if i > 0 {
            os.write_stdout(" ")
        }
        print_depth(rt_mem_ptr(v[i]), 0)
        i += 1
    }
    print_newline()
}

/* 带嵌套深度的递归打印：容器元素逐层展开，深度到 0 的叶子只打印类型名 */
export function print_depth(box: int, depth: int): void {
    if box == 0 {
        os.write_stdout("nil")
        return
    }
    var tag = rt_mem_load(box, 0)
    var v = rt_mem_load(box, 8)
    if tag == reflect.RtTag.Nil {
        os.write_stdout("nil")
        return
    }
    if tag == reflect.RtTag.Bool {
        if v != 0 {
            os.write_stdout("true")
        } else {
            os.write_stdout("false")
        }
        return
    }
    if tag == reflect.RtTag.Int || tag == reflect.RtTag.Uint {
        var si = strconv.itoa(v)
        prints(si)
        rt_release(si)
        return
    }
    if tag == reflect.RtTag.Float {
        var d = rt_mem_bits_f64(v)
        var sf = strconv.format_float_g(d)
        prints(sf)
        rt_release(sf)
        return
    }
    if v == 0 {
        os.write_stdout("nil")
        return
    }
    var kind = rt_mem_load(v, 24)
    if kind == reflect.RtKind.String {
        os.write_stdout(rt_mem_as_string(v))
        return
    }
    if kind == reflect.RtKind.Vector {
        os.write_stdout("[")
        var n = rt_mem_load(v, 32)
        var d2 = rt_mem_load(v, 48)
        var i = 0
        while i < n {
            if i > 0 {
                os.write_stdout(", ")
            }
            print_depth(d2 + i * 16, depth + 1)
            i += 1
        }
        os.write_stdout("]")
        return
    }
    if kind == reflect.RtKind.Map {
        os.write_stdout("{")
        var c3 = rt_mem_load(v, 40)
        var d3 = rt_mem_load(v, 48)
        var first = 1
        var i3 = 0
        while i3 < c3 {
            if rt_mem_load(d3, i3 * 32) != -1 {
                if first == 0 {
                    os.write_stdout(", ")
                }
                first = 0
                print_depth(d3 + i3 * 32, depth + 1)
                os.write_stdout(": ")
                print_depth(d3 + i3 * 32 + 16, depth + 1)
            }
            i3 += 1
        }
        os.write_stdout("}")
        return
    }
    if kind == reflect.RtKind.Set {
        os.write_stdout("Set{")
        var c4 = rt_mem_load(v, 40)
        var d4 = rt_mem_load(v, 48)
        var first4 = 1
        var i4 = 0
        while i4 < c4 {
            if rt_mem_load(d4, i4 * 32) != -1 {
                if first4 == 0 {
                    os.write_stdout(", ")
                }
                first4 = 0
                print_depth(d4 + i4 * 32, depth + 1)
            }
            i4 += 1
        }
        os.write_stdout("}")
        return
    }
    if kind == reflect.RtKind.Buffer {
        os.write_stdout("<Buffer len=")
        prints(strconv.itoa(rt_mem_load(v, 32)))
        os.write_stdout(">")
        return
    }
    if kind == reflect.RtKind.File {
        os.write_stdout("<File>")
        return
    }
    if kind == reflect.RtKind.Error {
        var nm = rt_mem_load(v, 56)
        if nm != 0 {
            print_cstr(nm)
        } else {
            os.write_stdout("Error")
        }
        var msg = rt_mem_load(v, 32)
        if msg != 0 {
            os.write_stdout("(")
            prints(msg)
            os.write_stdout(")")
        }
        return
    }
    if kind == reflect.RtKind.Event {
        os.write_stdout("<Event>")
        return
    }
    var tn = reflect.rt_type_name(v)
    os.write_stdout("<")
    if tn != 0 {
        print_cstr(tn)
    } else {
        os.write_stdout("object")
    }
    os.write_stdout(">")
}
