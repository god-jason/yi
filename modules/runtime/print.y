// ============================================================================
// YI 运行时 —— 打印
//
// 语言层的 print(...)/println(...) 变参**只接受 string**：编译器在调用点把
// 每个实参转换成字符串（基础类型走 Boolean/Integer/Float.toString，容器走
// 各自的 toString，泛型擦除值走 rt_box_text），再打包成 Vector<string> 传入。
//
// 对外入口（不带前缀）：
//   prints(s)       打印一个字符串（不加换行）
//   print_cstr(p)   打印 0 结尾的 C 字符串
//   print(...v)     打印一组字符串（空格分隔，不加换行）
//   println(...v)   打印一组字符串（空格分隔）+ 换行
//   rt_box_text(b)  装箱值 → 文本（容器 toString / 泛型值打印共用）
// ============================================================================

import "os"

import "strconv"

/* ---------------------------------------------------------------- 打印 */

/* 换行字节缓冲区（首次使用时建，走平台内存：不参与 ARC 记账） */
var g_nl_buf: int = 0

/* 展开紧凑容器元素用的临时 16 字节箱（首次使用时建，走平台内存） */
var g_tbox: int = 0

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
        *((Ptr<byte>)((int)g_nl_buf + 0)) = '\n'
    }
    os.write(-11, g_nl_buf, 1)
}

/* 打印一组字符串（空格分隔，不加换行） */
export function print(...v: string): void {
    var i = 0
    while i < v.length {
        if i > 0 {
            os.write_stdout(" ")
        }
        var s = v[i]
        os.write_stdout(s)
        i += 1
    }
}

/* 打印一组字符串（空格分隔）+ 换行 */
export function println(...v: string): void {
    var i = 0
    while i < v.length {
        if i > 0 {
            os.write_stdout(" ")
        }
        var s = v[i]
        os.write_stdout(s)
        i += 1
    }
    print_newline()
}

/* double 的位模式 → 文本。编译器在 (string)浮点表达式 与 print 的浮点实参上
 * 调用它：按位传递可以绕开"浮点实参寄存器"的 ABI 细节。 */
export function rt_float_text(bits: int): string {
    return strconv.format_float_g(strconv.bits_f64(bits))
}

/* ------------------------------------------------------------ 装箱值 → 文本 */

/* 紧凑元素还原成箱（sz/tag 来自容器头） */
function elemText(base: int, i: int, sz: int, tag: int): string {
    if sz == 16 {
        return rt_box_text(base + i * 16)
    }
    if g_tbox == 0 {
        g_tbox = os.alloc(16)
    }
    rt_coll_elem_box(g_tbox, base + i * sz, sz, tag)
    return rt_box_text(g_tbox)
}

/* 装箱值 → 文本：标量按数值格式，引用值按对象 kind 展开。
 * 容器逐层展开成 [..] / {..} 形式，与 print 的显示一致。 */
export function rt_box_text(box: int): string {
    if box == 0 {
        return "nil"
    }
    var tag = *((Ptr<int>)((int)box + 0))
    var v = *((Ptr<int>)((int)box + 8))
    if tag == Tag.Nil {
        return "nil"
    }
    if tag == Tag.Bool {
        if v != 0 {
            return "true"
        }
        return "false"
    }
    if tag == Tag.Int || tag == Tag.Uint {
        return strconv.itoa(v)
    }
    if tag == Tag.Float {
        return strconv.format_float_g(strconv.bits_f64(v))
    }
    if v == 0 {
        return "nil"
    }
    return rt_obj_text(v)
}

/* 对象 → 文本（容器按元素逐层展开；用户类只给类型名）。
 * 内置容器/字符串看对象头 flags（+16，创建方写入的内置 kind 标记）：
 * +24 是第一个用户字段，不能用来判定类型。 */
export function rt_obj_text(v: int): string {
    if v == 0 {
        return "nil"
    }
    var kind = *((Ptr<int>)((int)v + 16))
    if kind == Kind.String {
        return rt_mem_as_string(v)
    }
    if kind == Kind.Vector {
        var n = *((Ptr<int>)((int)v + 32))
        var d = *((Ptr<int>)((int)v + 48))
        var ez = *((Ptr<int>)((int)v + 56))
        var tg = *((Ptr<int>)((int)v + 64))
        var out = "["
        var i = 0
        while i < n {
            if i > 0 {
                out = out + ", "
            }
            out = out + elemText(d, i, ez, tg)
            i += 1
        }
        return out + "]"
    }
    if kind == Kind.Array {
        var an = *((Ptr<int>)((int)v + 32))
        var ad = *((Ptr<int>)((int)v + 48))
        var ae = *((Ptr<int>)((int)v + 56))
        var at = *((Ptr<int>)((int)v + 64))
        var aout = "["
        var ai = 0
        while ai < an {
            if ai > 0 {
                aout = aout + ", "
            }
            aout = aout + elemText(ad, ai, ae, at)
            ai += 1
        }
        return aout + "]"
    }
    if kind == Kind.Map {
        var mc = *((Ptr<int>)((int)v + 40))
        var md = *((Ptr<int>)((int)v + 48))
        var mout = "{"
        var mfirst = 1
        var mi = 0
        while mi < mc {
            if *((Ptr<int>)((int)md + (mi * 32))) != -1 {
                if mfirst == 0 {
                    mout = mout + ", "
                }
                mfirst = 0
                mout = mout + rt_box_text(md + mi * 32) + ": " + rt_box_text(md + mi * 32 + 16)
            }
            mi += 1
        }
        return mout + "}"
    }
    if kind == Kind.Set {
        var sc = *((Ptr<int>)((int)v + 40))
        var sd = *((Ptr<int>)((int)v + 48))
        var sout = "{"
        var sfirst = 1
        var si = 0
        while si < sc {
            if *((Ptr<int>)((int)sd + (si * 32))) != -1 {
                if sfirst == 0 {
                    sout = sout + ", "
                }
                sfirst = 0
                sout = sout + rt_box_text(sd + si * 32)
            }
            si += 1
        }
        return sout + "}"
    }
    if kind == Kind.Buffer {
        return "<Buffer len=" + strconv.itoa(*((Ptr<int>)((int)v + 32))) + ">"
    }
    if kind == Kind.File {
        return "<File>"
    }
    if kind == Kind.Error {
        var nm = *((Ptr<int>)((int)v + 56))
        var msg = *((Ptr<int>)((int)v + 32))
        var eout = ""
        if nm != 0 {
            eout = rt_mem_as_string(nm)
        } else {
            eout = "Error"
        }
        if msg != 0 {
            eout = eout + "(" + rt_mem_as_string(msg) + ")"
        }
        return eout
    }
    var tn = rt_type_name(v)
    if tn != 0 {
        return "<" + String.fromCString(tn) + ">"
    }
    return "<object>"
}
