// ============================================================================
// YI 标准库 —— core/string_ext
// 字符串工具（平台无关）。所有名字以 str_ 前缀，避免与其他模块冲突。
// ============================================================================

import "strconv"

/* 重复 n 次 */
export function str_repeat(s: string, n: int): string {
    var out = ""
    var i = 0
    while i < n {
        out = out + s
        i += 1
    }
    return out
}

/* 左侧补 pad 直到宽度为 width */
export function str_pad_left(s: string, width: int, pad: string): string {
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
export function str_pad_right(s: string, width: int, pad: string): string {
    var out = s
    if pad.length == 0 {
        return out
    }
    while out.length < width {
        out = out + pad
    }
    return out
}

export function str_is_digit(s: string): bool {
    if s.length == 0 {
        return false
    }
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c < '0' || c > '9' {
            return false
        }
        i += 1
    }
    return true
}

export function str_is_alpha(s: string): bool {
    if s.length == 0 {
        return false
    }
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        var lower = c >= 'a' && c <= 'z'
        var upper = c >= 'A' && c <= 'Z'
        if !lower && !upper {
            return false
        }
        i += 1
    }
    return true
}

export function str_is_space_char(c: int): bool {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

/* 去掉左侧空白 */
export function str_trim_left(s: string): string {
    var i = 0
    while i < s.length {
        if !str_is_space_char(s.charCodeAt(i)) {
            break
        }
        i += 1
    }
    return s.substring(i, s.length - i)
}

/* 去掉右侧空白 */
export function str_trim_right(s: string): string {
    var n = s.length
    while n > 0 {
        if !str_is_space_char(s.charCodeAt(n - 1)) {
            break
        }
        n -= 1
    }
    return s.substring(0, n)
}

/* 统计子串出现次数（不重叠） */
export function str_count(s: string, sub: string): int {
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
export function str_split_to(s: string, sep: string): Vector<string> {
    var out: Vector<string> = []
    if sep.length == 0 {
        out.push(s)
        return out
    }
    var start = 0
    var i = 0
    while i + sep.length <= s.length {
        if s.substring(i, sep.length) == sep {
            out.push(s.substring(start, i - start))
            i += sep.length
            start = i
        } else {
            i += 1
        }
    }
    out.push(s.substring(start, s.length - start))
    return out
}

/* 用分隔符连接字符串数组 */
export function str_join(xs: Vector<string>, sep: string): string {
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

export function str_reverse(s: string): string {
    var out = ""
    var i = s.length - 1
    while i >= 0 {
        out = out + s.substring(i, 1)
        i -= 1
    }
    return out
}

/* 十六进制字符串（不含前缀） */
export function str_hex(value: int, digits: int): string {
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
    out = str_pad_left(out, digits, "0")
    if negative {
        out = "-" + out
    }
    return out
}

/* 十六进制字符串转整数（支持前导 0x，非法字符停止） */
export function str_hex_to_int(s: string): int {
    var text = s
    if text.startsWith("0x") || text.startsWith("0X") {
        text = text.substring(2, text.length - 2)
    }
    var v = 0
    var i = 0
    while i < text.length {
        var c = text.charCodeAt(i)
        var d = -1
        if c >= '0' && c <= '9' {
            d = c - 48
        } else if c >= 'a' && c <= 'f' {
            d = c - 87
        } else if c >= 'A' && c <= 'F' {
            d = c - 55
        }
        if d < 0 {
            break
        }
        v = v * 16 + d
        i += 1
    }
    return v
}

export function str_index_of(s: string, sub: string): int {
    return s.indexOf(sub)
}

export function str_contains(s: string, sub: string): bool {
    return s.contains(sub)
}

export function str_starts_with(s: string, pre: string): bool {
    return s.startsWith(pre)
}

export function str_ends_with(s: string, suf: string): bool {
    return s.endsWith(suf)
}

/* 子串：从 start 起 cnt 个字符（越界裁剪） */
export function str_slice(s: string, start: int, cnt: int): string {
    var st = start
    var n = cnt
    if st < 0 {
        st = 0
    }
    if n < 0 {
        n = 0
    }
    if st + n > s.length {
        n = s.length - st
    }
    return s.substring(st, n)
}

export function str_replace(s: string, from: string, to: string): string {
    return s.replace(from, to)
}

export function str_upper(s: string): string {
    return s.toUpperCase()
}

export function str_lower(s: string): string {
    return s.toLowerCase()
}

export function str_to_int(s: string): int {
    return strconv.atoi(s)
}

export function str_to_float(s: string): float64 {
    return strconv.parse_float(s)
}

export function str_char_at(s: string, i: int): string {
    if i < 0 || i >= s.length {
        return ""
    }
    return s.substring(i, 1)
}

/* 居中补齐（左右加 pad，总宽 width） */
export function str_pad_center(s: string, width: int, pad: string): string {
    var out = s
    if pad.length == 0 {
        return out
    }
    var left = true
    while out.length < width {
        if left {
            out = pad + out
        } else {
            out = out + pad
        }
        left = !left
    }
    return out
}

/* 首字母大写，其余不变 */
export function str_capitalize(s: string): string {
    if s.length == 0 {
        return s
    }
    var c = s.charCodeAt(0)
    if c < 'a' || c > 'z' {
        return s
    }
    var head = s.substring(0, 1).toUpperCase()
    return head + s.substring(1, s.length - 1)
}

export function str_is_upper(s: string): bool {
    if s.length == 0 {
        return false
    }
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c >= 'a' && c <= 'z' {
            return false
        }
        i += 1
    }
    return true
}

export function str_is_lower(s: string): bool {
    if s.length == 0 {
        return false
    }
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c >= 'A' && c <= 'Z' {
            return false
        }
        i += 1
    }
    return true
}

/* 单词计数：以空白分隔 */
export function str_count_words(s: string): int {
    var n = 0
    var inWord = false
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if str_is_space_char(c) {
            inWord = false
        } else if !inWord {
            inWord = true
            n += 1
        }
        i += 1
    }
    return n
}

/* 比较忽略大小写 */
export function str_equals_ignore_case(a: string, b: string): bool {
    return a.toLowerCase() == b.toLowerCase()
}

/* 左侧去零（"0007" -> "7"） */
export function str_strip_leading_zeros(s: string): string {
    var i = 0
    while i < s.length - 1 && s.charCodeAt(i) == '0' {
        i += 1
    }
    return s.substring(i, s.length - i)
}

