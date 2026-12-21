// ============================================================================
// YI 标准库 —— crypto/base64
//
// 标准 Base64（RFC 4648）与十六进制编解码，只依赖字符串逐字节访问：
//   base64_encode(s)       文本 -> Base64 文本
//   base64_decode(s)       Base64 文本 -> 原始文本（非法字符忽略）
//   hex_encode(s)          文本 -> 十六进制
//   hex_decode(s)          十六进制 -> 文本
//   hex_encode_bytes(b)    字节数组 -> 十六进制（摘要输出用）
// ============================================================================

export function base64_alphabet(): string {
    return "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
}

export function base64_encode(s: string): string {
    var table = base64_alphabet()
    var out = ""
    var i = 0
    while i + 2 < s.length {
        var b0 = s.charCodeAt(i) & 255
        var b1 = s.charCodeAt(i + 1) & 255
        var b2 = s.charCodeAt(i + 2) & 255
        out = out + table.substring((b0 >> 2) & 63, 1)
        out = out + table.substring(((b0 & 3) << 4 | (b1 >> 4)) & 63, 1)
        out = out + table.substring(((b1 & 15) << 2 | (b2 >> 6)) & 63, 1)
        out = out + table.substring(b2 & 63, 1)
        i += 3
    }
    var rest = s.length - i
    if rest == 1 {
        var c0 = s.charCodeAt(i) & 255
        out = out + table.substring((c0 >> 2) & 63, 1)
        out = out + table.substring(((c0 & 3) << 4) & 63, 1)
        out = out + "=="
    } else if rest == 2 {
        var d0 = s.charCodeAt(i) & 255
        var d1 = s.charCodeAt(i + 1) & 255
        out = out + table.substring((d0 >> 2) & 63, 1)
        out = out + table.substring(((d0 & 3) << 4 | (d1 >> 4)) & 63, 1)
        out = out + table.substring(((d1 & 15) << 2) & 63, 1)
        out = out + "="
    }
    return out
}

/* 字符 -> 6 位值，非法返回 -1 */
export function base64_value(c: int): int {
    if c >= 'A' && c <= 'Z' {
        return c - 65
    }
    if c >= 'a' && c <= 'z' {
        return c - 97 + 26
    }
    if c >= '0' && c <= '9' {
        return c - 48 + 52
    }
    if c == '+' {
        return 62
    }
    if c == '/' {
        return 63
    }
    return -1
}

export function base64_decode(s: string): string {
    var buf = new Buffer()
    var acc = 0
    var bits = 0
    var i = 0
    while i < s.length {
        var v = base64_value(s.charCodeAt(i))
        i += 1
        if v < '\0' {
            continue
        }
        acc = (acc << 6) | v
        bits += 6
        if bits >= 8 {
            bits -= 8
            buf.writeUint8((acc >> bits) & 255)
        }
    }
    return buf.text()
}

export function hex_encode(s: string): string {
    var table = "0123456789abcdef"
    var out = ""
    var i = 0
    while i < s.length {
        var b = s.charCodeAt(i) & 255
        out = out + table.substring((b >> 4) & 15, 1)
        out = out + table.substring(b & 15, 1)
        i += 1
    }
    return out
}

export function base64_hex_value(c: int): int {
    if c >= '0' && c <= '9' {
        return c - 48
    }
    if c >= 'a' && c <= 'f' {
        return c - 87
    }
    if c >= 'A' && c <= 'F' {
        return c - 55
    }
    return -1
}

export function hex_decode(s: string): string {
    var buf = new Buffer()
    var hi = -1
    var i = 0
    while i < s.length {
        var v = base64_hex_value(s.charCodeAt(i))
        i += 1
        if v < '\0' {
            continue
        }
        if hi < 0 {
            hi = v
        } else {
            buf.writeUint8(hi * 16 + v)
            hi = -1
        }
    }
    return buf.text()
}

/* 字节数组 -> 十六进制文本 */
export function hex_encode_bytes(b: byte[]): string {
    var digits = "0123456789abcdef"
    var out = ""
    if b == nil {
        return out
    }
    var i = 0
    while i < b.length {
        var v = b[i] & 255
        out = out + digits.substring((v >> 4) & 15, 1) + digits.substring(v & 15, 1)
        i += 1
    }
    return out
}
