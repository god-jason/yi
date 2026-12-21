// ============================================================================
// YI 标准库 —— encoding/util
//
// 编解码共用的小工具：
//   write_utf8(buf, cp)   向 Buffer 追加一个码点的 UTF-8 编码
//   hex_val(c)            十六进制字符 → 数值（非法返回 -1）
//   trim_text(s)          去掉首尾空白（空格/制表/回车/换行）
// ============================================================================


export function write_utf8(buf: Buffer, cp: int): void {
    if cp < 128 {
        buf.writeUint8(cp)
    } else if cp < 2048 {
        buf.writeUint8(192 + (cp >> 6))
        buf.writeUint8(128 + (cp & 63))
    } else if cp < 65536 {
        buf.writeUint8(224 + (cp >> 12))
        buf.writeUint8(128 + ((cp >> 6) & 63))
        buf.writeUint8(128 + (cp & 63))
    } else {
        buf.writeUint8(240 + (cp >> 18))
        buf.writeUint8(128 + ((cp >> 12) & 63))
        buf.writeUint8(128 + ((cp >> 6) & 63))
        buf.writeUint8(128 + (cp & 63))
    }
}

export function hex_val(c: int): int {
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

/* 去掉首尾空白（空格/制表/回车/换行） */
export function trim_text(s: string): string {
    var a = 0
    var b = s.length
    while a < b {
        var c = s.charCodeAt(a)
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
            a += 1
        } else {
            break
        }
    }
    while b > a {
        var c2 = s.charCodeAt(b - 1)
        if c2 == ' ' || c2 == '\t' || c2 == '\n' || c2 == '\r' {
            b -= 1
        } else {
            break
        }
    }
    if b <= a {
        return ""
    }
    return s.substring(a, b - a)
}

/* ------------------------------------------------------------ 恒等编解码 */
