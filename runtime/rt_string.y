// ============================================================================
// YI 运行时（YI 语言实现）—— 字符串
//
// 字符串对象（kind=1）的构造、比较、拼接、查找、替换、解析与格式化。
// 布局：kind@24 len@32 cap@40 data@48（data 指向 UTF-8 字节）
// ============================================================================

/* ---------------------------------------------------------------- 字符串 */

/* 新建指定长度的字符串对象（内容未初始化，末尾补 0）
 * 返回类型写作 string，避免调用点做 int→string 的数值转换；实际是对象指针。 */
export function rt_str_alloc(n: int): string {
    var o = new RtObj()
    o.kind = 1
    o.len = n
    o.data = rt_alloc(n + 1)
    Memory.store8(o.data, n, 0)
    /* 对象头 flags 标记"字符串"：rt_destroy 据此归还 data 缓冲 */
    Memory.store(o, 16, 1)
    return o
}

export function rt_str_from_cstr(p: int, n: int): string {
    var o = rt_str_alloc(n)
    if n > 0 {
        rt_memcpy(Memory.load(o, 48), p, n)
    }
    return o
}

export function rt_string_new_static(cstr: int): string {
    return rt_str_from_cstr(cstr, rt_strlen(cstr))
}

export function rt_string_new(cstr: int): string {
    return rt_str_from_cstr(cstr, rt_strlen(cstr))
}

export function rt_string_from_bool(v: int): string {
    if v != 0 {
        return "true"
    }
    return "false"
}

/* 十进制整数格式化（不依赖 printf）：一次分配字符串对象，
 * 数字从缓冲区尾部向前写，最后把数据指针前移到位（不再复制）。 */
export function rt_string_from_i64(v: int): string {
    var cap = 24
    var o = rt_str_alloc(cap)
    var d = Memory.load(o, 48)
    var neg = 0
    var x = v
    if x < 0 {
        neg = 1
        x = 0 - x
    }
    var pos = cap
    if x == 0 {
        pos -= 1
        Memory.store8(d, pos, 48)
    } else {
        while x > 0 {
            pos -= 1
            Memory.store8(d, pos, 48 + (x - (x / 10) * 10))
            x = x / 10
        }
        if neg == 1 {
            pos -= 1
            Memory.store8(d, pos, 45)
        }
    }
    Memory.store(o, RtOff.Len, cap - pos)
    Memory.store(o, RtOff.Data, d + pos)
    /* 数据指针前移了：把缓冲块起点记到 aux，销毁时按它归还整块 */
    Memory.store(o, RtOff.Aux, d)
    return o
}

/* 浮点格式化收尾：复制出字符串后归还临时缓冲区（ARC 之外的显式回收） */
function rt_f64_finish(buf: int, dig: int, n: int): string {
    var s = rt_str_from_cstr(buf, n)
    if dig != 0 {
        rt_free(dig)
    }
    rt_free(buf)
    return s
}

/* 浮点格式化：自实现 %g 风格（6 位有效数字，去掉尾随 0） */
export function rt_string_from_f64(v: float): string {
    var buf = rt_alloc(64)
    var o = 0
    var x = v
    var neg = 0
    if x != x {
        return "nan"
    }
    if x < 0.0 {
        neg = 1
        x = 0.0 - x
    }
    if x > 1.0e308 {
        if neg == 1 {
            return "-inf"
        }
        return "inf"
    }
    if neg == 1 {
        Memory.store8(buf, o, 45)
        o += 1
    }
    if x == 0.0 {
        Memory.store8(buf, o, 48)
        o += 1
        return rt_f64_finish(buf, 0, o)
    }
    /* 数量级：x = t * 10^k，t ∈ [1,10) */
    var k = 0
    var t = x
    while t >= 10.0 {
        t = t / 10.0
        k += 1
    }
    while t < 1.0 {
        t = t * 10.0
        k -= 1
    }
    /* 6 位有效数字（末位四舍五入） */
    var n = (int)(t * 100000.0 + 0.5)
    if n >= 1000000 {
        n = 100000
        k += 1
        t = t / 10.0
    }
    var dig = rt_alloc(8)
    var q = n
    var i = 5
    while i >= 0 {
        var d = q - (q / 10) * 10
        Memory.store8(dig, i, 48 + d)
        q = q / 10
        i -= 1
    }
    if k >= 6 || k < -4 {
        /* 科学计数法：d[.ffff]e±XX */
        Memory.store8(buf, o, Memory.load8(dig, 0))
        o += 1
        var last = 5
        while last > 0 {
            if Memory.load8(dig, last) != 48 {
                break
            }
            last -= 1
        }
        if last > 0 {
            Memory.store8(buf, o, 46)
            o += 1
            i = 1
            while i <= last {
                Memory.store8(buf, o, Memory.load8(dig, i))
                o += 1
                i += 1
            }
        }
        Memory.store8(buf, o, 101)
        o += 1
        if k < 0 {
            Memory.store8(buf, o, 45)
            o += 1
            k = 0 - k
        } else {
            Memory.store8(buf, o, 43)
            o += 1
        }
        var e2 = k
        if e2 < 10 {
            Memory.store8(buf, o, 48)
            o += 1
        }
        o = rt_put_num(buf, o, e2, 2)
        return rt_f64_finish(buf, dig, o)
    }
    if k >= 0 {
        /* 定点：整数部分 k+1 位，其余为小数 */
        i = 0
        while i <= k {
            Memory.store8(buf, o, Memory.load8(dig, i))
            o += 1
            i += 1
        }
        var lastf = 5
        while lastf > k {
            if Memory.load8(dig, lastf) != 48 {
                break
            }
            lastf -= 1
        }
        if lastf > k {
            Memory.store8(buf, o, 46)
            o += 1
            i = k + 1
            while i <= lastf {
                Memory.store8(buf, o, Memory.load8(dig, i))
                o += 1
                i += 1
            }
        }
        return rt_f64_finish(buf, dig, o)
    }
    /* 0.00ddd */
    Memory.store8(buf, o, 48)
    o += 1
    Memory.store8(buf, o, 46)
    o += 1
    var z = 0 - k - 1
    while z > 0 {
        Memory.store8(buf, o, 48)
        o += 1
        z -= 1
    }
    var lastz = 5
    while lastz > 0 {
        if Memory.load8(dig, lastz) != 48 {
            break
        }
        lastz -= 1
    }
    i = 0
    while i <= lastz {
        Memory.store8(buf, o, Memory.load8(dig, i))
        o += 1
        i += 1
    }
    return rt_f64_finish(buf, dig, o)
}

export function rt_string_len(s: int): int {
    if s == 0 {
        return 0
    }
    return Memory.load(s, 32)
}

export function rt_string_is_empty(s: int): int {
    if rt_string_len(s) == 0 {
        return 1
    }
    return 0
}

export function rt_string_eq(a: int, b: int): int {
    if a == b {
        return 1
    }
    if a == 0 || b == 0 {
        return 0
    }
    var la = Memory.load(a, 32)
    var lb = Memory.load(b, 32)
    if la != lb {
        return 0
    }
    if la == 0 {
        return 1
    }
    if rt_memcmp(Memory.load(a, 48), Memory.load(b, 48), la) == 0 {
        return 1
    }
    return 0
}

export function rt_string_cmp(a: int, b: int): int {
    var la = rt_string_len(a)
    var lb = rt_string_len(b)
    var n = la
    if lb < n {
        n = lb
    }
    var i = 0
    while i < n {
        var ca = Memory.load8(Memory.load(a, 48), i)
        var cb = Memory.load8(Memory.load(b, 48), i)
        if ca < cb {
            return -1
        }
        if ca > cb {
            return 1
        }
        i += 1
    }
    if la < lb {
        return -1
    }
    if la > lb {
        return 1
    }
    return 0
}

export function rt_string_concat(a: int, b: int): string {
    var la = rt_string_len(a)
    var lb = rt_string_len(b)
    var o = rt_str_alloc(la + lb)
    var d = Memory.load(o, 48)
    if la > 0 {
        rt_memcpy(d, Memory.load(a, 48), la)
    }
    if lb > 0 {
        rt_memcpy(d + la, Memory.load(b, 48), lb)
    }
    return o
}

export function rt_string_at(s: int, i: int): int {
    var n = rt_string_len(s)
    if i < 0 || i >= n {
        return ""
    }
    return rt_string_substring(s, i, 1)
}

export function rt_string_char_code_at(s: int, i: int): int {
    var n = rt_string_len(s)
    if i < 0 || i >= n {
        return -1
    }
    return Memory.load8(Memory.load(s, 48), i)
}

/* 截取子串：返回类型写作 string（实际是字符串对象指针） */
export function rt_string_substring(s: int, start: int, len: int): string {
    var n = rt_string_len(s)
    var st = start
    if st < 0 {
        st = 0
    }
    if st > n {
        st = n
    }
    var ln = len
    if ln < 0 || st + ln > n {
        ln = n - st
    }
    var o = rt_str_alloc(ln)
    if ln > 0 {
        rt_memcpy(Memory.load(o, 48), Memory.load(s, 48) + st, ln)
    }
    return o
}

export function rt_string_index_of(s: int, sub: int): int {
    var n = rt_string_len(s)
    var m = rt_string_len(sub)
    if m == 0 {
        return 0
    }
    if m > n {
        return -1
    }
    var i = 0
    while i + m <= n {
        if rt_memcmp(Memory.load(s, 48) + i, Memory.load(sub, 48), m) == 0 {
            return i
        }
        i += 1
    }
    return -1
}

export function rt_string_contains(s: int, sub: int): int {
    if rt_string_index_of(s, sub) >= 0 {
        return 1
    }
    return 0
}

export function rt_string_starts_with(s: int, pre: int): int {
    var m = rt_string_len(pre)
    if m > rt_string_len(s) {
        return 0
    }
    if rt_memcmp(Memory.load(s, 48), Memory.load(pre, 48), m) == 0 {
        return 1
    }
    return 0
}

export function rt_string_ends_with(s: int, suf: int): int {
    var n = rt_string_len(s)
    var m = rt_string_len(suf)
    if m > n {
        return 0
    }
    if rt_memcmp(Memory.load(s, 48) + (n - m), Memory.load(suf, 48), m) == 0 {
        return 1
    }
    return 0
}

export function rt_string_trim(s: int): string {
    var n = rt_string_len(s)
    var d = Memory.load(s, 48)
    var a = 0
    while a < n {
        var c = Memory.load8(d, a)
        if c != 32 && c != 9 && c != 13 && c != 10 {
            break
        }
        a += 1
    }
    var b = n
    while b > a {
        var c2 = Memory.load8(d, b - 1)
        if c2 != 32 && c2 != 9 && c2 != 13 && c2 != 10 {
            break
        }
        b -= 1
    }
    return rt_string_substring(s, a, b - a)
}

export function rt_string_upper(s: int): string {
    var n = rt_string_len(s)
    var o = rt_str_alloc(n)
    var i = 0
    while i < n {
        var c = Memory.load8(Memory.load(s, 48), i)
        if c >= 97 && c <= 122 {
            c = c - 32
        }
        Memory.store8(Memory.load(o, 48), i, c)
        i += 1
    }
    return o
}

export function rt_string_lower(s: int): string {
    var n = rt_string_len(s)
    var o = rt_str_alloc(n)
    var i = 0
    while i < n {
        var c = Memory.load8(Memory.load(s, 48), i)
        if c >= 65 && c <= 90 {
            c = c + 32
        }
        Memory.store8(Memory.load(o, 48), i, c)
        i += 1
    }
    return o
}

export function rt_string_self(s: int): int {
    return s
}

export function rt_string_replace(s: int, from: int, to: int): string {
    var n = rt_string_len(s)
    var m = rt_string_len(from)
    if m == 0 {
        return s
    }
    var acc = ""
    var i = 0
    var last = 0
    while i + m <= n {
        if rt_memcmp(Memory.load(s, 48) + i, Memory.load(from, 48), m) == 0 {
            acc = rt_string_concat(acc, rt_string_substring(s, last, i - last))
            acc = rt_string_concat(acc, to)
            i += m
            last = i
        } else {
            i += 1
        }
    }
    acc = rt_string_concat(acc, rt_string_substring(s, last, n - last))
    return acc
}

/* 装箱值转字符串：按标签分派（泛型值拼接/打印用） */
export function rt_box_text(b: int): int {
    if b == 0 {
        return ""
    }
    var tag = Memory.load(b, 0)
    var v = Memory.load(b, 8)
    if tag == 5 {
        return v
    }
    if tag == 0 {
        return "nil"
    }
    if tag == 1 {
        return rt_string_from_bool(v)
    }
    if tag == 4 {
        return rt_string_from_f64(Memory.bitsF64(v))
    }
    return rt_string_from_i64(v)
}

/* 把字符串打包成 16 字节装箱值（运行时内部往泛型容器里放字符串用） */
export function rt_box_str(s: int): int {
    var b = rt_alloc(16)
    Memory.store(b, 0, 5)
    Memory.store(b, 8, s)
    return b
}

export function rt_string_split(s: string, sep: string): int {
    var arr = new Vector<string>()
    var n = rt_string_len(s)
    var m = rt_string_len(sep)
    if m == 0 {
        arr.add(rt_box_str(s))
        return arr
    }
    var i = 0
    var last = 0
    while i + m <= n {
        if rt_memcmp(Memory.load(s, 48) + i, Memory.load(sep, 48), m) == 0 {
            arr.add(rt_box_str(rt_string_substring(s, last, i - last)))
            i += m
            last = i
        } else {
            i += 1
        }
    }
    arr.add(rt_box_str(rt_string_substring(s, last, n - last)))
    return arr
}

/* 十进制解析（替代 strtoll） */
export function rt_parse_i64(p: int): int {
    var i = 0
    while 1 == 1 {
        var c = Memory.load8(p, i)
        if c == 32 || c == 9 || c == 10 || c == 13 {
            i += 1
        } else {
            break
        }
    }
    var neg = 0
    var c0 = Memory.load8(p, i)
    if c0 == 45 {
        neg = 1
        i += 1
    } else if c0 == 43 {
        i += 1
    }
    var r = 0
    while 1 == 1 {
        var c2 = Memory.load8(p, i)
        if c2 < 48 || c2 > 57 {
            break
        }
        r = r * 10 + (c2 - 48)
        i += 1
    }
    if neg == 1 {
        return 0 - r
    }
    return r
}

export function rt_string_to_int(s: int): int {
    if s == 0 {
        return 0
    }
    return rt_parse_i64(Memory.load(s, 48))
}

/* 十进制浮点解析（替代 atof）：[+-]ddd[.ddd][eE[+-]ddd] */
export function rt_parse_f64(p: int): float {
    var i = 0
    while 1 == 1 {
        var c = Memory.load8(p, i)
        if c == 32 || c == 9 || c == 10 || c == 13 {
            i += 1
        } else {
            break
        }
    }
    var neg = 0
    if Memory.load8(p, i) == 45 {
        neg = 1
        i += 1
    } else if Memory.load8(p, i) == 43 {
        i += 1
    }
    var v = 0.0
    var digits = 0
    while 1 == 1 {
        var c2 = Memory.load8(p, i)
        if c2 < 48 || c2 > 57 {
            break
        }
        v = v * 10.0 + (float)(c2 - 48)
        digits += 1
        i += 1
    }
    if Memory.load8(p, i) == 46 {
        i += 1
        var scale = 0.1
        while 1 == 1 {
            var c3 = Memory.load8(p, i)
            if c3 < 48 || c3 > 57 {
                break
            }
            v = v + (float)(c3 - 48) * scale
            scale = scale * 0.1
            digits += 1
            i += 1
        }
    }
    var e = Memory.load8(p, i)
    if digits > 0 && (e == 101 || e == 69) {
        i += 1
        var eneg = 0
        if Memory.load8(p, i) == 45 {
            eneg = 1
            i += 1
        } else if Memory.load8(p, i) == 43 {
            i += 1
        }
        var ev = 0
        while 1 == 1 {
            var c4 = Memory.load8(p, i)
            if c4 < 48 || c4 > 57 {
                break
            }
            if ev < 1000 {
                ev = ev * 10 + (c4 - 48)
            }
            i += 1
        }
        while ev > 0 {
            if eneg == 1 {
                v = v / 10.0
            } else {
                v = v * 10.0
            }
            ev -= 1
        }
    }
    if neg == 1 {
        if v == 0.0 {
            /* 负零：0.0 - 0.0 仍是 +0.0，用除以 -1 取得 -0.0（.double -0.0 依赖它） */
            return 0.0 / (0.0 - 1.0)
        }
        return 0.0 - v
    }
    return v
}

export function rt_string_to_float(s: int): float {
    if s == 0 {
        return 0.0
    }
    return rt_parse_f64(Memory.load(s, 48))
}

