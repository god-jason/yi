// ============================================================================
// YI 标准库 —— strconv/int
//
// 整数与数字文本互转（纯 YI 实现）：
//   parse_int(s, base)   带符号/0x0b0o 前缀解析（base=0 自动判定）
//   atoi(s)              十进制整数
//   itoa(v) / itoa_base(v, base)  整数转文本（2..36）
//   int_digits(v)        十进制位数
//   is_int(s)            是否整数字面量
//   pow10_int(n)         10 的 n 次方（整数）
// ============================================================================

/* 10 的 n 次方（整数，只支持非负） */
export function pow10_int(n: int): int {
    var v = 1
    var i = 0
    while i < n {
        v = v * 10
        i += 1
    }
    return v
}

/* 整数转任意进制文本（2..36，小写字母） */
export function itoa_base(v: int, base: int): string {
    var b = base
    if b < 2 || b > '$' {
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

/* 整数转十进制文本（一次分配，数字从缓冲区尾部向前写，最后把数据指针前移；
 * aux 记原始块起点，供对象销毁时归还整块缓冲） */
export function itoa(v: int): string {
    var cap = 24
    var o = String.alloc(cap)
    var d = o.data
    var neg = false
    var x = v
    if x < 0 {
        neg = true
        x = 0 - x
    }
    var pos = cap
    if x == 0 {
        pos -= 1
        *((Ptr<byte>)((int)d + pos)) = '0'
    } else {
        while x > 0 {
            pos -= 1
            *((Ptr<byte>)((int)d + pos)) = '0' + (x - (x / 10) * 10)
            x = x / 10
        }
        if neg {
            pos -= 1
            *((Ptr<byte>)((int)d + pos)) = '-'
        }
    }
    o.len = cap - pos
    o.data = d + pos
    o.aux = d
    return o
}

/* 解析整数：允许前后空白、正负号；base=0 时按 0x/0b/0o 自动判定；
 * 非法字符处停止，全无数字时返回 0。 */
export function parse_int(s: string, base: int): int {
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
    var b = base
    if b == '\0' {
        b = 10
        if i + 1 < txt.length && txt.charCodeAt(i) == '0' {
            var p = txt.charCodeAt(i + 1)
            if p == 'x' || p == 'X' {
                b = 16
                i += 2
            } else if p == 'b' || p == 'B' {
                b = 2
                i += 2
            } else if p == 'o' || p == 'O' {
                b = 8
                i += 2
            }
        }
    } else if b == 16 && i + 1 < txt.length && txt.charCodeAt(i) == '0' {
        var p16 = txt.charCodeAt(i + 1)
        if p16 == 'x' || p16 == 'X' {
            i += 2
        }
    }
    var v = 0
    while i < txt.length {
        var c = txt.charCodeAt(i)
        var d = -1
        if c >= '0' && c <= '9' {
            d = c - 48
        } else if c >= 'a' && c <= 'z' {
            d = c - 87
        } else if c >= 'A' && c <= 'Z' {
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

export function atoi(s: string): int {
    return parse_int(s, 10)
}

/* 解析浮点：整数部分 + 小数部分 + 可选指数（e/E） */
export function int_digits(v: int): int {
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

export function is_int(s: string): bool {
    var t = s.trim()
    if t.length == 0 {
        return false
    }
    var i = 0
    var c0 = t.charCodeAt(0)
    if c0 == '-' || c0 == '+' {
        i = 1
    }
    if i >= t.length {
        return false
    }
    while i < t.length {
        var c = t.charCodeAt(i)
        if c < '0' || c > '9' {
            return false
        }
        i += 1
    }
    return true
}

/* 文本判定：整数或小数或科学计数法 */
