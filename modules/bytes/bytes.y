// ============================================================================
// YI 标准库 —— bytes
//
// 原生字节数组 byte[] 的工具集（平台无关）：
//   构造 / 转换：empty / from / from_string / to_string / copy
//   切片拼接：slice / concat / repeat
//   查找比较：index_of / last_index_of / contains /
//             equals / compare / starts_with / ends_with
//   原地修改：fill / reverse / copy_into
//   编解码：  to_hex / from_hex
//
// 名字不带包名前缀：from_string / to_hex / index_of …
// ============================================================================

import "reflect"
export function empty(n: int): byte[] {
    var cnt = n
    if cnt < 0 {
        cnt = 0
    }
    return new byte[](cnt)
}

/* 字符串 → 字节数组（长度为字符串字节数）：字符串与 byte[] 的互转入口 */
export function from(s: string): byte[] {
    var n = 0
    if s != nil {
        n = *((Ptr<int>)((int)s + 32))
    }
    var out = new Array<int>()
    out.length = n
    out.cap = n
    out.esz = 1
    out.etag = reflect.Tag.Uint
    var bytes = n
    if bytes < 8 {
        bytes = 8
    }
    var d = rt_alloc(bytes)
    memset(d, 0, bytes)
    if n > 0 {
        memcpy(d, *((Ptr<int>)((int)s + 48)), n)
    }
    out.data = d
    return out
}

export function from_string(s: string): byte[] {
    return from(s)
}

/* 字节数组 -> 字符串（按原始字节，不做编码转换） */
export function to_string(b: byte[]): string {
    if b == nil {
        return ""
    }
    var buf = new Buffer()
    var i = 0
    while i < b.length {
        buf.writeUint8(b[i] & 255)
        i += 1
    }
    return buf.text()
}

export function copy(b: byte[]): byte[] {
    if b == nil {
        return new byte[](0)
    }
    var out = new byte[](b.length)
    var i = 0
    while i < b.length {
        out[i] = b[i] & 255
        i += 1
    }
    return out
}

/* 截取 [start, start+cnt)（越界裁剪） */
export function slice(b: byte[], start: int, cnt: int): byte[] {
    if b == nil {
        return new byte[](0)
    }
    var st = start
    var n = cnt
    if st < 0 {
        st = 0
    }
    if n < 0 {
        n = 0
    }
    if st > b.length {
        st = b.length
    }
    if st + n > b.length {
        n = b.length - st
    }
    var out = new byte[](n)
    var i = 0
    while i < n {
        out[i] = b[st + i] & 255
        i += 1
    }
    return out
}

export function concat(a: byte[], b: byte[]): byte[] {
    var an = 0
    var bn = 0
    if a != nil {
        an = a.length
    }
    if b != nil {
        bn = b.length
    }
    var out = new byte[](an + bn)
    var i = 0
    while i < an {
        out[i] = a[i] & 255
        i += 1
    }
    var j = 0
    while j < bn {
        out[an + j] = b[j] & 255
        j += 1
    }
    return out
}

export function repeat(b: byte[], n: int): byte[] {
    if b == nil || n <= 0 {
        return new byte[](0)
    }
    var out = new byte[](b.length * n)
    var k = 0
    while k < n {
        var i = 0
        while i < b.length {
            out[k * b.length + i] = b[i] & 255
            i += 1
        }
        k += 1
    }
    return out
}

export function equals(a: byte[], b: byte[]): bool {
    if a == nil || b == nil {
        return a == nil && b == nil
    }
    if a.length != b.length {
        return false
    }
    var i = 0
    while i < a.length {
        if (a[i] & 255) != (b[i] & 255) {
            return false
        }
        i += 1
    }
    return true
}

/* 字典序比较：a < b 返回 -1，相等 0，a > b 返回 1 */
export function compare(a: byte[], b: byte[]): int {
    var an = 0
    var bn = 0
    if a != nil {
        an = a.length
    }
    if b != nil {
        bn = b.length
    }
    var n = an
    if bn < n {
        n = bn
    }
    var i = 0
    while i < n {
        var x = a[i] & 255
        var y = b[i] & 255
        if x < y {
            return -1
        }
        if x > y {
            return 1
        }
        i += 1
    }
    if an < bn {
        return -1
    }
    if an > bn {
        return 1
    }
    return 0
}

/* 子序列首次出现位置（找不到 -1） */
export function index_of(hay: byte[], needle: byte[]): int {
    if hay == nil || needle == nil {
        return -1
    }
    if needle.length == 0 {
        return 0
    }
    if needle.length > hay.length {
        return -1
    }
    var i = 0
    while i + needle.length <= hay.length {
        var k = 0
        var ok = true
        while k < needle.length {
            if (hay[i + k] & 255) != (needle[k] & 255) {
                ok = false
                break
            }
            k += 1
        }
        if ok {
            return i
        }
        i += 1
    }
    return -1
}

/* 子序列最后一次出现位置 */
export function last_index_of(hay: byte[], needle: byte[]): int {
    if hay == nil || needle == nil {
        return -1
    }
    if needle.length == 0 {
        return hay.length
    }
    if needle.length > hay.length {
        return -1
    }
    var i = hay.length - needle.length
    while i >= 0 {
        var k = 0
        var ok = true
        while k < needle.length {
            if (hay[i + k] & 255) != (needle[k] & 255) {
                ok = false
                break
            }
            k += 1
        }
        if ok {
            return i
        }
        i -= 1
    }
    return -1
}

export function contains(hay: byte[], needle: byte[]): bool {
    return index_of(hay, needle) >= 0
}

export function starts_with(b: byte[], pre: byte[]): bool {
    if b == nil || pre == nil {
        return false
    }
    if pre.length > b.length {
        return false
    }
    var i = 0
    while i < pre.length {
        if (b[i] & 255) != (pre[i] & 255) {
            return false
        }
        i += 1
    }
    return true
}

export function ends_with(b: byte[], suf: byte[]): bool {
    if b == nil || suf == nil {
        return false
    }
    if suf.length > b.length {
        return false
    }
    var off = b.length - suf.length
    var i = 0
    while i < suf.length {
        if (b[off + i] & 255) != (suf[i] & 255) {
            return false
        }
        i += 1
    }
    return true
}

/* 原地填充 */
export function fill(b: byte[], v: int): void {
    if b == nil {
        return
    }
    var i = 0
    while i < b.length {
        b[i] = v & 255
        i += 1
    }
}

/* 原地反转 */
export function reverse(b: byte[]): void {
    if b == nil {
        return
    }
    var i = 0
    var j = b.length - 1
    while i < j {
        var t = b[i] & 255
        b[i] = b[j] & 255
        b[j] = t
        i += 1
        j -= 1
    }
}

/* 把 src 复制进 dst 的 off 位置（越界裁剪），返回写入字节数 */
export function copy_into(dst: byte[], off: int, src: byte[]): int {
    if dst == nil || src == nil {
        return 0
    }
    var o = off
    if o < 0 {
        o = 0
    }
    if o >= dst.length {
        return 0
    }
    var n = src.length
    if o + n > dst.length {
        n = dst.length - o
    }
    var i = 0
    while i < n {
        dst[o + i] = src[i] & 255
        i += 1
    }
    return n
}

/* 十六进制文本（小写，无前缀） */
export function to_hex(b: byte[]): string {
    var table = "0123456789abcdef"
    if b == nil {
        return ""
    }
    var out = ""
    var i = 0
    while i < b.length {
        var v = b[i] & 255
        out = out + table.substring((v >> 4) & 15, 1)
        out = out + table.substring(v & 15, 1)
        i += 1
    }
    return out
}

/* 十六进制文本 -> 字节数组（忽略非法字符，奇数个时丢弃末尾半字节） */
export function from_hex(s: string): byte[] {
    var buf = new Buffer()
    var hi = -1
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        var v = -1
        if c >= '0' && c <= '9' {
            v = c - 48
        } else if c >= 'a' && c <= 'f' {
            v = c - 87
        } else if c >= 'A' && c <= 'F' {
            v = c - 55
        }
        i += 1
        if v < 0 {
            continue
        }
        if hi < 0 {
            hi = v
        } else {
            buf.writeUint8(hi * 16 + v)
            hi = -1
        }
    }
    return buf.bytes()
}

/* 统计子序列出现次数（不重叠） */
export function count(hay: byte[], needle: byte[]): int {
    var n = 0
    if hay == nil || needle == nil || needle.length == 0 {
        return 0
    }
    var i = 0
    while i + needle.length <= hay.length {
        var k = 0
        var ok = true
        while k < needle.length {
            if (hay[i + k] & 255) != (needle[k] & 255) {
                ok = false
                break
            }
            k += 1
        }
        if ok {
            n += 1
            i += needle.length
        } else {
            i += 1
        }
    }
    return n
}
