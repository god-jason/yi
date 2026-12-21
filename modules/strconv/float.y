// ============================================================================
// YI 标准库 —— strconv/float
//
// 浮点文本互转（纯 YI 实现，不依赖 libc 的 printf/strtod）：
//   parse_float(s) / atof(s)      解析（符号 + 小数 + 指数）
//   format_float(v, prec)         定点格式化（四舍五入）
//   format_float6(v)              默认 6 位小数
//   format_sci(v, prec)           科学计数法
//   is_float(s)                   是否浮点字面量
// ============================================================================

export function parse_float(s: string): float {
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
        intPart = intPart * 10.0 + (float)(c - 48)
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
            frac = frac * 10.0 + (float)(c2 - 48)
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
        v = v * pow10(exp)
    }
    if neg {
        return -v
    }
    return v
}

export function atof(s: string): float {
    return parse_float(s)
}

/* 浮点定点格式化：保留 prec 位小数（四舍五入），负数带前导 - */
export function format_float(v: float, prec: int): string {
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
    var scaled = (int)round(x * (float)scaleInt)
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
export function format_float6(v: float): string {
    return format_float(v, 6)
}

/* 科学计数法：mantissa e±NN */
export function format_sci(v: float, prec: int): string {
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
