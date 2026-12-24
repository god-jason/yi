// ============================================================================
// YI 标准库 —— unicode
//
// 字符（码点）分类与 UTF-8 编解码（平台无关，纯 YI 实现）：
//   uni_is_upper / isLower / isDigit / isLetter / isAlnum / isSpace
//   uni_is_punct / isControl / isPrintable        码点判定
//   uni_to_upper / uni_to_lower                    单字符大小写
//   uni_upper_str / uni_lower_str                  ASCII 文本大小写
//   uni_rune_len(cp)                              UTF-8 所需字节数
//   uni_utf8_encode(cp)                           码点 -> UTF-8 文本
//   uni_utf8_encode_all(cps)                       码点数组 -> UTF-8 文本
//   uni_utf8_at(bytes, i)                         读取指定位置的码点
//   uni_utf8_next(bytes, i)                       下一码点起始下标
//   uni_utf8_decode(bytes) / uni_utf8_decode_str    解码为码点数组
//   uni_utf8_count(s)                             UTF-8 文本的码点个数
//
// 说明：分类覆盖 ASCII 与 Latin-1 常用区间；非法 UTF-8 序列解码为 U+FFFD。
// ============================================================================

import "bytes"
import "strconv"

export function uni_is_upper(c: int): bool {
    if c >= 'A' && c <= 'Z' {
        return true
    }
    if c >= 192 && c <= 222 && c != 215 {
        return true
    }
    return false
}

export function uni_is_lower(c: int): bool {
    if c >= 'a' && c <= 'z' {
        return true
    }
    if c >= 223 && c <= 255 && c != 247 {
        return true
    }
    return false
}

export function uni_is_digit(c: int): bool {
    return c >= '0' && c <= '9'
}

export function uni_is_letter(c: int): bool {
    return uni_is_upper(c) || uni_is_lower(c)
}

export function uni_is_alnum(c: int): bool {
    return uni_is_letter(c) || uni_is_digit(c)
}

export function uni_is_space(c: int): bool {
    if c == ' ' || c == '\t' || c == '\n' || c == 11 || c == 12 || c == '\r' {
        return true
    }
    if c == 160 {
        return true
    }
    return false
}

export function uni_is_control(c: int): bool {
    if c < ' ' {
        return true
    }
    if c >= 127 && c < 160 {
        return true
    }
    return false
}

export function uni_is_printable(c: int): bool {
    if c < ' ' || c == 127 {
        return false
    }
    return true
}

export function uni_is_punct(c: int): bool {
    if !uni_is_printable(c) {
        return false
    }
    if uni_is_alnum(c) || uni_is_space(c) {
        return false
    }
    return true
}

export function uni_to_upper(c: int): int {
    if c >= 'a' && c <= 'z' {
        return c - 32
    }
    if c >= 224 && c <= 254 && c != 247 {
        return c - 32
    }
    return c
}

export function uni_to_lower(c: int): int {
    if c >= 'A' && c <= 'Z' {
        return c + 32
    }
    if c >= 192 && c <= 222 && c != 215 {
        return c + 32
    }
    return c
}

/* ASCII 文本转大写（非 ASCII 字节保持不变） */
export function uni_upper_str(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c >= 'a' && c <= 'z' {
            out = out + s.substring(i, 1).toUpperCase()
        } else {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out
}

export function uni_lower_str(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c >= 'A' && c <= 'Z' {
            out = out + s.substring(i, 1).toLowerCase()
        } else {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out
}

/* UTF-8 编码一个码点需要的字节数 */
export function uni_rune_len(cp: int): int {
    if cp < 0 {
        return 1
    }
    if cp < 128 {
        return 1
    }
    if cp < 2048 {
        return 2
    }
    if cp < 65536 {
        return 3
    }
    if cp < 1114112 {
        return 4
    }
    return 1
}

/* 码点 -> UTF-8 文本 */
export function uni_utf8_encode(cp: int): string {
    var buf = new Buffer()
    var c = cp
    if c < '\0' {
        c = 65533
    }
    if c < 128 {
        buf.writeUint8(c)
    } else if c < 2048 {
        buf.writeUint8(192 | (c >> 6))
        buf.writeUint8(128 | (c & 63))
    } else if c < 65536 {
        buf.writeUint8(224 | (c >> 12))
        buf.writeUint8(128 | ((c >> 6) & 63))
        buf.writeUint8(128 | (c & 63))
    } else {
        buf.writeUint8(240 | (c >> 18))
        buf.writeUint8(128 | ((c >> 12) & 63))
        buf.writeUint8(128 | ((c >> 6) & 63))
        buf.writeUint8(128 | (c & 63))
    }
    return buf.text()
}

/* 码点数组 -> UTF-8 文本 */
export function uni_utf8_encode_all(cps: Vector<int>): string {
    var out = ""
    var i = 0
    while i < cps.length {
        out = out + uni_utf8_encode(cps[i])
        i += 1
    }
    return out
}

/* 读取字节数组 i 处的码点（非法序列返回 U+FFFD） */
export function uni_utf8_at(b: byte[], i: int): int {
    if b == nil || i < 0 || i >= b.length {
        return 0
    }
    var c0 = b[i] & 255
    if c0 < 128 {
        return c0
    }
    if c0 >= 194 && c0 <= 223 {
        if i + 1 >= b.length {
            return 65533
        }
        var c1 = b[i + 1] & 255
        if c1 < 128 || c1 > 191 {
            return 65533
        }
        return ((c0 & 31) << 6) | (c1 & 63)
    }
    if c0 >= 224 && c0 <= 239 {
        if i + 2 >= b.length {
            return 65533
        }
        var d1 = b[i + 1] & 255
        var d2 = b[i + 2] & 255
        if d1 < 128 || d1 > 191 || d2 < 128 || d2 > 191 {
            return 65533
        }
        return ((c0 & 15) << 12) | ((d1 & 63) << 6) | (d2 & 63)
    }
    if c0 >= 240 && c0 <= 244 {
        if i + 3 >= b.length {
            return 65533
        }
        var e1 = b[i + 1] & 255
        var e2 = b[i + 2] & 255
        var e3 = b[i + 3] & 255
        if e1 < 128 || e1 > 191 || e2 < 128 || e2 > 191 || e3 < 128 || e3 > 191 {
            return 65533
        }
        return ((c0 & 7) << 18) | ((e1 & 63) << 12) | ((e2 & 63) << 6) | (e3 & 63)
    }
    return 65533
}

/* 下一码点起始下标 */
export function uni_utf8_next(b: byte[], i: int): int {
    if b == nil || i < 0 || i >= b.length {
        return b.length
    }
    var c0 = b[i] & 255
    var n = 1
    if c0 >= 194 && c0 <= 223 {
        n = 2
    } else if c0 >= 224 && c0 <= 239 {
        n = 3
    } else if c0 >= 240 && c0 <= 244 {
        n = 4
    }
    var next = i + n
    if next > b.length {
        next = b.length
    }
    return next
}

/* 字节数组解码为码点数组 */
export function uni_utf8_decode(b: byte[]): Vector<int> {
    var out: Vector<int> = []
    if b == nil {
        return out
    }
    var i = 0
    while i < b.length {
        out.push(uni_utf8_at(b, i))
        i = uni_utf8_next(b, i)
    }
    return out
}

/* UTF-8 文本解码为码点数组 */
export function uni_utf8_decode_str(s: string): Vector<int> {
    return uni_utf8_decode(bytes.from(s))
}

/* UTF-8 文本的码点个数 */
export function uni_utf8_count(s: string): int {
    var b = bytes.from(s)
    var n = 0
    var i = 0
    while i < b.length {
        n += 1
        i = uni_utf8_next(b, i)
    }
    return n
}

/* 码点数组 -> 十六进制文本（U+4E2D 形式） */
export function uni_rune_name(cp: int): string {
    var h = strconv.itoa_base(cp, 16).toUpperCase()
    while h.length < 4 {
        h = "0" + h
    }
    return "U+" + h
}
