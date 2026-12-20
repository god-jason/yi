// ============================================================================
// YI 标准库 —— strconv
//
// 字符串与数字/布尔之间的转换（平台无关，纯 YI 实现）：
//   sc_atoi / sc_itoa / sc_itoaBase   十进制与任意进制整数
//   sc_parseInt(s, base)              带符号、0x/0b/0o 前缀的整数解析
//   sc_parseFloat / sc_formatFloat    浮点解析与定点格式化
//   sc_parseBool / sc_boolText        布尔文本
//   sc_quote / sc_unquote             带转义的引号字符串
//   sc_isInt / sc_isFloat / sc_isBool 文本判定
//
// 说明：所有名字以 sc_ 前缀；浮点格式化不依赖内建 Math.pow（改用整数幂）。
// ============================================================================

/* 10 的 n 次方（浮点，n 可为负） */
export function sc_pow10(n: int): float {
    var v = 1.0
    var i = 0
    if n >= 0 {
        while i < n {
            v = v * 10.0
            i += 1
        }
    } else {
        while i < -n {
            v = v / 10.0
            i += 1
        }
    }
    return v
}

/* 10 的 n 次方（整数，只支持非负） */
export function sc_pow10Int(n: int): int {
    var v = 1
    var i = 0
    while i < n {
        v = v * 10
        i += 1
    }
    return v
}

/* 整数转任意进制文本（2..36，小写字母） */
export function sc_itoaBase(v: int, base: int): string {
    var b = base
    if b < 2 || b > 36 {
        b = 10
    }
    var alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"
    var neg = v < 0
    var n = v
    if neg {
        n = -n
    }
    var out = ""
    if n == 0 {
        out = "0"
    }
    while n > 0 {
        var d = n % b
        out = alphabet.substring((int)d, 1) + out
        n = n / b
    }
    if neg {
        out = "-" + out
    }
    return out
}

export function sc_itoa(v: int): string {
    return (string)v
}

/* 解析整数：允许前后空白、正负号；base=0 时按 0x/0b/0o 自动判定；
 * 非法字符处停止，全无数字时返回 0。 */
export function sc_parseInt(s: string, base: int): int {
    var txt = s.trim()
    var i = 0
    var neg = false
    if i < txt.length {
        var c0 = txt.charCodeAt(i)
        if c0 == 45 {
            neg = true
            i += 1
        } else if c0 == 43 {
            i += 1
        }
    }
    var b = base
    if b == 0 {
        b = 10
        if i + 1 < txt.length && txt.charCodeAt(i) == 48 {
            var p = txt.charCodeAt(i + 1)
            if p == 120 || p == 88 {
                b = 16
                i += 2
            } else if p == 98 || p == 66 {
                b = 2
                i += 2
            } else if p == 111 || p == 79 {
                b = 8
                i += 2
            }
        }
    } else if b == 16 && i + 1 < txt.length && txt.charCodeAt(i) == 48 {
        var p16 = txt.charCodeAt(i + 1)
        if p16 == 120 || p16 == 88 {
            i += 2
        }
    }
    var v = 0
    while i < txt.length {
        var c = txt.charCodeAt(i)
        var d = -1
        if c >= 48 && c <= 57 {
            d = c - 48
        } else if c >= 97 && c <= 122 {
            d = c - 87
        } else if c >= 65 && c <= 90 {
            d = c - 55
        }
        if d < 0 || d >= b {
            break
        }
        v = v * b + d
        i += 1
    }
    if neg {
        return -v
    }
    return v
}

export function sc_atoi(s: string): int {
    return sc_parseInt(s, 10)
}

/* 解析浮点：整数部分 + 小数部分 + 可选指数（e/E） */
export function sc_parseFloat(s: string): float {
    var txt = s.trim()
    var i = 0
    var neg = false
    if i < txt.length {
        var c0 = txt.charCodeAt(i)
        if c0 == 45 {
            neg = true
            i += 1
        } else if c0 == 43 {
            i += 1
        }
    }
    var intPart = 0.0
    while i < txt.length {
        var c = txt.charCodeAt(i)
        if c < 48 || c > 57 {
            break
        }
        intPart = intPart * 10.0 + (float)(c - 48)
        i += 1
    }
    var frac = 0.0
    var scale = 1.0
    if i < txt.length && txt.charCodeAt(i) == 46 {
        i += 1
        while i < txt.length {
            var c2 = txt.charCodeAt(i)
            if c2 < 48 || c2 > 57 {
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
        if ce == 101 || ce == 69 {
            i += 1
            var eneg = false
            if i < txt.length {
                var cs = txt.charCodeAt(i)
                if cs == 45 {
                    eneg = true
                    i += 1
                } else if cs == 43 {
                    i += 1
                }
            }
            while i < txt.length {
                var cd = txt.charCodeAt(i)
                if cd < 48 || cd > 57 {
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
        v = v * sc_pow10(exp)
    }
    if neg {
        return -v
    }
    return v
}

export function sc_atof(s: string): float {
    return sc_parseFloat(s)
}

/* 浮点定点格式化：保留 prec 位小数（四舍五入），负数带前导 - */
export function sc_formatFloat(v: float, prec: int): string {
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
    var scaleInt = sc_pow10Int(p)
    var scaled = (int)Math.round(x * (float)scaleInt)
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
export function sc_formatFloat6(v: float): string {
    return sc_formatFloat(v, 6)
}

/* 科学计数法：mantissa e±NN */
export function sc_formatSci(v: float, prec: int): string {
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
    var out = sc_formatFloat(x, prec)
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

export function sc_parseBool(s: string): bool {
    var t = s.trim().toLowerCase()
    if t == "true" || t == "1" || t == "yes" || t == "on" || t == "y" {
        return true
    }
    return false
}

export function sc_boolText(b: bool): string {
    if b {
        return "true"
    }
    return "false"
}

/* 文本判定：可选符号 + 十进制数字 */
export function sc_isInt(s: string): bool {
    var t = s.trim()
    if t.length == 0 {
        return false
    }
    var i = 0
    var c0 = t.charCodeAt(0)
    if c0 == 45 || c0 == 43 {
        i = 1
    }
    if i >= t.length {
        return false
    }
    while i < t.length {
        var c = t.charCodeAt(i)
        if c < 48 || c > 57 {
            return false
        }
        i += 1
    }
    return true
}

/* 文本判定：整数或小数或科学计数法 */
export function sc_isFloat(s: string): bool {
    var t = s.trim()
    if t.length == 0 {
        return false
    }
    var i = 0
    var c0 = t.charCodeAt(0)
    if c0 == 45 || c0 == 43 {
        i = 1
    }
    var digits = 0
    while i < t.length {
        var c = t.charCodeAt(i)
        if c >= 48 && c <= 57 {
            digits += 1
            i += 1
        } else {
            break
        }
    }
    if i < t.length && t.charCodeAt(i) == 46 {
        i += 1
        while i < t.length {
            var c2 = t.charCodeAt(i)
            if c2 >= 48 && c2 <= 57 {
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
        if ce != 101 && ce != 69 {
            return false
        }
        i += 1
        if i < t.length {
            var cs = t.charCodeAt(i)
            if cs == 45 || cs == 43 {
                i += 1
            }
        }
        if i >= t.length {
            return false
        }
        while i < t.length {
            var cd = t.charCodeAt(i)
            if cd < 48 || cd > 57 {
                return false
            }
            i += 1
        }
    }
    return true
}

export function sc_isBool(s: string): bool {
    var t = s.trim().toLowerCase()
    return t == "true" || t == "false" || t == "1" || t == "0"
}

/* 生成带引号、带转义的文本（"a\nb" 之类） */
export function sc_quote(s: string): string {
    var out = "\""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == 34 {
            out = out + "\\\""
        } else if c == 92 {
            out = out + "\\\\"
        } else if c == 10 {
            out = out + "\\n"
        } else if c == 13 {
            out = out + "\\r"
        } else if c == 9 {
            out = out + "\\t"
        } else {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out + "\""
}

/* 去掉首尾引号并还原转义 */
export function sc_unquote(s: string): string {
    var t = s.trim()
    var start = 0
    var end = t.length
    if end > 1 && t.charCodeAt(0) == 34 && t.charCodeAt(end - 1) == 34 {
        start = 1
        end = end - 1
    }
    var out = ""
    var i = start
    while i < end {
        var c = t.charCodeAt(i)
        if c == 92 && i + 1 < end {
            var e = t.charCodeAt(i + 1)
            if e == 110 {
                out = out + "\n"
            } else if e == 114 {
                out = out + "\r"
            } else if e == 116 {
                out = out + "\t"
            } else if e == 34 {
                out = out + "\""
            } else if e == 92 {
                out = out + "\\"
            } else {
                out = out + t.substring(i + 1, 1)
            }
            i += 2
        } else {
            out = out + t.substring(i, 1)
            i += 1
        }
    }
    return out
}

/* 十进制位数（0 算 1 位） */
export function sc_intDigits(v: int): int {
    var n = v
    if n < 0 {
        n = -n
    }
    var c = 1
    while n >= 10 {
        n = n / 10
        c += 1
    }
    return c
}
