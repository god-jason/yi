// ============================================================================
// YI 标准库 —— core/string_ext
// 字符串工具（平台无关）。所有名字以 str_ 前缀，避免与其他模块冲突。
// ============================================================================

/* 重复 n 次 */
function str_repeat(s: string, n: int): string {
    var out = ""
    var i = 0
    while i < n {
        out = out + s
        i += 1
    }
    return out
}

/* 左侧补 pad 直到宽度为 width */
function str_padLeft(s: string, width: int, pad: string): string {
    var out = s
    if pad.length == 0 {
        return out
    }
    while out.length < width {
        out = pad + out
    }
    return out
}

/* 右侧补 pad 直到宽度为 width */
function str_padRight(s: string, width: int, pad: string): string {
    var out = s
    if pad.length == 0 {
        return out
    }
    while out.length < width {
        out = out + pad
    }
    return out
}

function str_isDigit(s: string): bool {
    if s.length == 0 {
        return false
    }
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c < 48 || c > 57 {
            return false
        }
        i += 1
    }
    return true
}

function str_isAlpha(s: string): bool {
    if s.length == 0 {
        return false
    }
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        var lower = c >= 97 && c <= 122
        var upper = c >= 65 && c <= 90
        if !lower && !upper {
            return false
        }
        i += 1
    }
    return true
}

function str_isSpaceChar(c: int): bool {
    return c == 32 || c == 9 || c == 13 || c == 10
}

/* 去掉左侧空白 */
function str_trimLeft(s: string): string {
    var i = 0
    while i < s.length {
        if !str_isSpaceChar(s.charCodeAt(i)) {
            break
        }
        i += 1
    }
    return s.substring(i, s.length - i)
}

/* 去掉右侧空白 */
function str_trimRight(s: string): string {
    var n = s.length
    while n > 0 {
        if !str_isSpaceChar(s.charCodeAt(n - 1)) {
            break
        }
        n -= 1
    }
    return s.substring(0, n)
}

/* 统计子串出现次数（不重叠） */
function str_count(s: string, sub: string): int {
    if sub.length == 0 {
        return 0
    }
    var n = 0
    var i = 0
    while i + sub.length <= s.length {
        if s.substring(i, sub.length) == sub {
            n += 1
            i += sub.length
        } else {
            i += 1
        }
    }
    return n
}

/* 按分隔符切分为数组 */
function str_splitTo(s: string, sep: string): Array<string> {
    var out: Array<string> = []
    if sep.length == 0 {
        out.add(s)
        return out
    }
    var start = 0
    var i = 0
    while i + sep.length <= s.length {
        if s.substring(i, sep.length) == sep {
            out.add(s.substring(start, i - start))
            i += sep.length
            start = i
        } else {
            i += 1
        }
    }
    out.add(s.substring(start, s.length - start))
    return out
}

/* 用分隔符连接字符串数组 */
function str_join(xs: Array<string>, sep: string): string {
    var out = ""
    var i = 0
    while i < xs.length {
        if i > 0 {
            out = out + sep
        }
        out = out + xs[i]
        i += 1
    }
    return out
}

function str_reverse(s: string): string {
    var out = ""
    var i = s.length - 1
    while i >= 0 {
        out = out + s.substring(i, 1)
        i -= 1
    }
    return out
}

/* 十六进制字符串（不含前缀） */
function str_hex(value: int, digits: int): string {
    var alphabet = "0123456789abcdef"
    var v = value
    var negative = false
    if v < 0 {
        negative = true
        v = -v
    }
    var out = ""
    if v == 0 {
        out = "0"
    }
    while v > 0 {
        var d = v % 16
        out = alphabet.substring((int)d, 1) + out
        v = v / 16
    }
    out = str_padLeft(out, digits, "0")
    if negative {
        out = "-" + out
    }
    return out
}
