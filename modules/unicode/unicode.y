// ============================================================================
// YI 标准库 —— unicode
//
// 字符（码点）分类与 UTF-8 编解码（平台无关，纯 YI 实现）：
//   uni_isUpper / isLower / isDigit / isLetter / isAlnum / isSpace
//   uni_isPunct / isControl / isPrintable        码点判定
//   uni_toUpper / uni_toLower                    单字符大小写
//   uni_upperStr / uni_lowerStr                  ASCII 文本大小写
//   uni_runeLen(cp)                              UTF-8 所需字节数
//   uni_utf8Encode(cp)                           码点 -> UTF-8 文本
//   uni_utf8EncodeAll(cps)                       码点数组 -> UTF-8 文本
//   uni_utf8At(bytes, i)                         读取指定位置的码点
//   uni_utf8Next(bytes, i)                       下一码点起始下标
//   uni_utf8Decode(bytes) / uni_utf8DecodeStr    解码为码点数组
//   uni_utf8Count(s)                             UTF-8 文本的码点个数
//
// 说明：分类覆盖 ASCII 与 Latin-1 常用区间；非法 UTF-8 序列解码为 U+FFFD。
// ============================================================================

export function uni_isUpper(c: int): bool {
    if c >= 65 && c <= 90 {
        return true
    }
    if c >= 192 && c <= 222 && c != 215 {
        return true
    }
    return false
}

export function uni_isLower(c: int): bool {
    if c >= 97 && c <= 122 {
        return true
    }
    if c >= 223 && c <= 255 && c != 247 {
        return true
    }
    return false
}

export function uni_isDigit(c: int): bool {
    return c >= 48 && c <= 57
}

export function uni_isLetter(c: int): bool {
    return uni_isUpper(c) || uni_isLower(c)
}

export function uni_isAlnum(c: int): bool {
    return uni_isLetter(c) || uni_isDigit(c)
}

export function uni_isSpace(c: int): bool {
    if c == 32 || c == 9 || c == 10 || c == 11 || c == 12 || c == 13 {
        return true
    }
    if c == 160 {
        return true
    }
    return false
}

export function uni_isControl(c: int): bool {
    if c < 32 {
        return true
    }
    if c >= 127 && c < 160 {
        return true
    }
    return false
}

export function uni_isPrintable(c: int): bool {
    if c < 32 || c == 127 {
        return false
    }
    return true
}

export function uni_isPunct(c: int): bool {
    if !uni_isPrintable(c) {
        return false
    }
    if uni_isAlnum(c) || uni_isSpace(c) {
        return false
    }
    return true
}

export function uni_toUpper(c: int): int {
    if c >= 97 && c <= 122 {
        return c - 32
    }
    if c >= 224 && c <= 254 && c != 247 {
        return c - 32
    }
    return c
}

export function uni_toLower(c: int): int {
    if c >= 65 && c <= 90 {
        return c + 32
    }
    if c >= 192 && c <= 222 && c != 215 {
        return c + 32
    }
    return c
}

/* ASCII 文本转大写（非 ASCII 字节保持不变） */
export function uni_upperStr(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c >= 97 && c <= 122 {
            out = out + s.substring(i, 1).toUpperCase()
        } else {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out
}

export function uni_lowerStr(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c >= 65 && c <= 90 {
            out = out + s.substring(i, 1).toLowerCase()
        } else {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out
}

/* UTF-8 编码一个码点需要的字节数 */
export function uni_runeLen(cp: int): int {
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
export function uni_utf8Encode(cp: int): string {
    var buf = new Buffer()
    var c = cp
    if c < 0 {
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
export function uni_utf8EncodeAll(cps: Vector<int>): string {
    var out = ""
    var i = 0
    while i < cps.length {
        out = out + uni_utf8Encode(cps[i])
        i += 1
    }
    return out
}

/* 读取字节数组 i 处的码点（非法序列返回 U+FFFD） */
export function uni_utf8At(b: byte[], i: int): int {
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
export function uni_utf8Next(b: byte[], i: int): int {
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
export function uni_utf8Decode(b: byte[]): Vector<int> {
    var out: Vector<int> = []
    if b == nil {
        return out
    }
    var i = 0
    while i < b.length {
        out.add(uni_utf8At(b, i))
        i = uni_utf8Next(b, i)
    }
    return out
}

/* UTF-8 文本解码为码点数组 */
export function uni_utf8DecodeStr(s: string): Vector<int> {
    return uni_utf8Decode(bytes_ofString(s))
}

/* UTF-8 文本的码点个数 */
export function uni_utf8Count(s: string): int {
    var b = bytes_ofString(s)
    var n = 0
    var i = 0
    while i < b.length {
        n += 1
        i = uni_utf8Next(b, i)
    }
    return n
}

/* 码点数组 -> 十六进制文本（U+4E2D 形式） */
export function uni_runeName(cp: int): string {
    var h = sc_itoaBase(cp, 16).toUpperCase()
    while h.length < 4 {
        h = "0" + h
    }
    return "U+" + h
}
