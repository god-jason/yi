// ============================================================================
// YI 标准库 —— strconv/float64
//
// 浮点文本互转（纯 YI 实现，不依赖 libc 的 printf/strtod）：
//   parse_float(s) / atof(s)      解析（符号 + 小数 + 指数）
//   format_float(v, prec)         定点格式化（四舍五入）
//   format_float6(v)              默认 6 位小数
//   format_float_g(v)             %g 风格（6 位有效数字，float64 → string 的默认格式）
//   format_sci(v, prec)           科学计数法
//   is_float(s)                   是否浮点字面量
// ============================================================================

import "math"

/* 浮点值与 64 位位模式互转（按存储重新解释，不改变任何位）：
 * 编译器不再提供位模式内建原语，这里用指针语法实现。 */
export function f64_bits(f: float64): int {
    var v: float64 = f
    var p: Ptr<int> = (Ptr<int>)&v
    return *p
}

export function bits_f64(b: int): float64 {
    var v: int = b
    var p: Ptr<float64> = (Ptr<float64>)&v
    return *p
}

export function parse_float(s: string): float64 {
    var txt = s.trim()
    var i = 0
    var neg = false
    if i < txt.length {
        var c0 = txt.charCodeAt(i)
        if c0 == '-' {
            neg = true
            i += 1
        } else if c0 == '+' {
            i += 1
        }
    }
    var intPart = 0.0
    while i < txt.length {
        var c = txt.charCodeAt(i)
        if c < '0' || c > '9' {
            break
        }
        intPart = intPart * 10.0 + (float64)(c - 48)
        i += 1
    }
    var frac = 0.0
    var scale = 1.0
    if i < txt.length && txt.charCodeAt(i) == '.' {
        i += 1
        while i < txt.length {
            var c2 = txt.charCodeAt(i)
            if c2 < '0' || c2 > '9' {
                break
            }
            frac = frac * 10.0 + (float64)(c2 - 48)
            scale = scale * 10.0
            i += 1
        }
    }
    var exp = 0
    if i < txt.length {
        var ce = txt.charCodeAt(i)
        if ce == 'e' || ce == 'E' {
            i += 1
            var eneg = false
            if i < txt.length {
                var cs = txt.charCodeAt(i)
                if cs == '-' {
                    eneg = true
                    i += 1
                } else if cs == '+' {
                    i += 1
                }
            }
            while i < txt.length {
                var cd = txt.charCodeAt(i)
                if cd < '0' || cd > '9' {
                    break
                }
                exp = exp * 10 + (cd - 48)
                i += 1
            }
            if eneg {
                exp = -exp
            }
        }
    }
    var v = intPart + frac / scale
    if exp != 0 {
        v = v * math.pow10(exp)
    }
    if neg {
        return -v
    }
    return v
}

export function atof(s: string): float64 {
    return parse_float(s)
}

/* 浮点定点格式化：保留 prec 位小数（四舍五入），负数带前导 - */
export function format_float(v: float64, prec: int): string {
    var p = prec
    if p < 0 {
        p = 0
    }
    if p > 9 {
        p = 9
    }
    var x = v
    var neg = false
    if x < 0.0 {
        neg = true
        x = -x
    }
    var scaleInt = pow10_int(p)
    var scaled = (int)math.round(x * (float64)scaleInt)
    var ipart = scaled / scaleInt
    var fpart = scaled % scaleInt
    var out = (string)ipart
    if p > 0 {
        var fs = (string)fpart
        while fs.length < p {
            fs = "0" + fs
        }
        out = out + "." + fs
    }
    if neg && (ipart != 0 || fpart != 0) {
        out = "-" + out
    }
    return out
}

/* 默认 6 位小数 */
export function format_float6(v: float64): string {
    return format_float(v, 6)
}

/* 复制出字符串后归还临时缓冲区 */
function fmt_finish(buf: int, dig: int, n: int): string {
    var s = String.fromCStringN(buf, n)
    if dig != 0 {
        rt_free(dig)
    }
    rt_free(buf)
    return s
}

/* %g 风格：6 位有效数字、去掉尾随 0；数量级过大/过小时用科学计数法。
 * 编译器把 float64 → string（`(string)1.5`、`"a" + 1.5`）也走这里。 */
export function format_float_g(v: float64): string {
    var buf = rt_alloc(64)
    var o = 0
    var x = v
    var neg = 0
    if x != x {
        rt_free(buf)
        return "nan"
    }
    if x < 0.0 {
        neg = 1
        x = 0.0 - x
    }
    if x > 1.0e308 {
        rt_free(buf)
        if neg == 1 {
            return "-inf"
        }
        return "inf"
    }
    if neg == 1 {
        *((Ptr<byte>)((int)buf + o)) = '-'
        o += 1
    }
    if x == 0.0 {
        *((Ptr<byte>)((int)buf + o)) = '0'
        o += 1
        return fmt_finish(buf, 0, o)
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
        *((Ptr<byte>)((int)dig + i)) = '0' + d
        q = q / 10
        i -= 1
    }
    if k >= 6 || k < -4 {
        /* 科学计数法：d[.ffff]e±XX */
        *((Ptr<byte>)((int)buf + o)) = *((Ptr<byte>)((int)dig + 0))
        o += 1
        var last = 5
        while last > 0 {
            if *((Ptr<byte>)((int)dig + last)) != '0' {
                break
            }
            last -= 1
        }
        if last > 0 {
            *((Ptr<byte>)((int)buf + o)) = '.'
            o += 1
            i = 1
            while i <= last {
                *((Ptr<byte>)((int)buf + o)) = *((Ptr<byte>)((int)dig + i))
                o += 1
                i += 1
            }
        }
        *((Ptr<byte>)((int)buf + o)) = 'e'
        o += 1
        if k < 0 {
            *((Ptr<byte>)((int)buf + o)) = '-'
            o += 1
            k = 0 - k
        } else {
            *((Ptr<byte>)((int)buf + o)) = '+'
            o += 1
        }
        var e2 = k
        if e2 < 10 {
            /* 至少两位指数（与 %g 一致） */
            *((Ptr<byte>)((int)buf + o)) = '0'
            o += 1
            o = mem_put_num(buf, o, e2, 1)
        } else if e2 >= 100 {
            /* 三位指数（1e+307）：mem_put_num 按固定宽度输出，必须给足 3 位，
             * 否则百位会被丢掉（曾输出成 07） */
            o = mem_put_num(buf, o, e2, 3)
        } else {
            o = mem_put_num(buf, o, e2, 2)
        }
        return fmt_finish(buf, dig, o)
    }
    if k >= 0 {
        /* 定点：整数部分 k+1 位，其余为小数 */
        i = 0
        while i <= k {
            *((Ptr<byte>)((int)buf + o)) = *((Ptr<byte>)((int)dig + i))
            o += 1
            i += 1
        }
        var lastf = 5
        while lastf > k {
            if *((Ptr<byte>)((int)dig + lastf)) != '0' {
                break
            }
            lastf -= 1
        }
        if lastf > k {
            *((Ptr<byte>)((int)buf + o)) = '.'
            o += 1
            i = k + 1
            while i <= lastf {
                *((Ptr<byte>)((int)buf + o)) = *((Ptr<byte>)((int)dig + i))
                o += 1
                i += 1
            }
        }
        return fmt_finish(buf, dig, o)
    }
    /* 0.00ddd */
    *((Ptr<byte>)((int)buf + o)) = '0'
    o += 1
    *((Ptr<byte>)((int)buf + o)) = '.'
    o += 1
    var z = 0 - k - 1
    while z > 0 {
        *((Ptr<byte>)((int)buf + o)) = '0'
        o += 1
        z -= 1
    }
    var lastz = 5
    while lastz > 0 {
        if *((Ptr<byte>)((int)dig + lastz)) != '0' {
            break
        }
        lastz -= 1
    }
    i = 0
    while i <= lastz {
        *((Ptr<byte>)((int)buf + o)) = *((Ptr<byte>)((int)dig + i))
        o += 1
        i += 1
    }
    return fmt_finish(buf, dig, o)
}

/* 科学计数法：mantissa e±NN */
export function format_sci(v: float64, prec: int): string {
    var x = v
    var neg = false
    if x < 0.0 {
        neg = true
        x = -x
    }
    var e = 0
    if x != 0.0 {
        while x >= 10.0 {
            x = x / 10.0
            e += 1
        }
        while x < 1.0 {
            x = x * 10.0
            e -= 1
        }
    }
    var out = format_float(x, prec)
    var esign = "+"
    var eabs = e
    if e < 0 {
        esign = "-"
        eabs = -e
    }
    var etxt = (string)eabs
    if etxt.length < 2 {
        etxt = "0" + etxt
    }
    out = out + "e" + esign + etxt
    if neg {
        out = "-" + out
    }
    return out
}

export function is_float(s: string): bool {
    var t = s.trim()
    if t.length == 0 {
        return false
    }
    var i = 0
    var c0 = t.charCodeAt(0)
    if c0 == '-' || c0 == '+' {
        i = 1
    }
    var digits = 0
    while i < t.length {
        var c = t.charCodeAt(i)
        if c >= '0' && c <= '9' {
            digits += 1
            i += 1
        } else {
            break
        }
    }
    if i < t.length && t.charCodeAt(i) == '.' {
        i += 1
        while i < t.length {
            var c2 = t.charCodeAt(i)
            if c2 >= '0' && c2 <= '9' {
                digits += 1
                i += 1
            } else {
                break
            }
        }
    }
    if digits == 0 {
        return false
    }
    if i < t.length {
        var ce = t.charCodeAt(i)
        if ce != 'e' && ce != 'E' {
            return false
        }
        i += 1
        if i < t.length {
            var cs = t.charCodeAt(i)
            if cs == '-' || cs == '+' {
                i += 1
            }
        }
        if i >= t.length {
            return false
        }
        while i < t.length {
            var cd = t.charCodeAt(i)
            if cd < '0' || cd > '9' {
                return false
            }
            i += 1
        }
    }
    return true
}
