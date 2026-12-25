// ============================================================================
// YI 标准库 —— compress/tar
//
// tar（ustar）归档读写，纯 YI 实现：
//   var tw = new TarWriter()
//   tw.push("dir/a.txt", from_string("hello"))
//   var bytes = tw.bytes()
//
//   var tr = new TarReader(bytes)
//   tr.entries()              条目名列表
//   tr.read("dir/a.txt")      读出条目字节
//   tr.has("dir/a.txt")       是否存在
//
//   tar_entries / tar_read / tar_has 为兼容函数。
//
// 每个成员 = 512 字节头（名字/权限/大小/校验和）+ 数据（补齐到 512 的倍数），
// 结尾是两个全零块。生成的归档可被 tar 命令直接解开。
// ============================================================================

import "strconv"
/* 把 v 写成 width 字节的八进制字段（前导 0，末字节 NUL） */
function tar_put_octal(h: Buffer, off: int, width: int, v: int) {
    var digits = strconv.itoa_base(v, 8)
    var need = width - 1
    while digits.length < need {
        digits = "0" + digits
    }
    var i = 0
    while i < need {
        h.setUint8(off + i, digits.charCodeAt(i))
        i += 1
    }
    h.setUint8(off + need, 0)
}

/* 512 字节头 */
function tar_header(name: string, size: int): byte[] {
    var h = new Buffer()
    h.resize(512)
    var i = 0
    while i < name.length && i < 100 {
        h.setUint8(i, name.charCodeAt(i))
        i += 1
    }
    tar_put_octal(h, 100, 8, 420)            /* 权限 0644 */
    tar_put_octal(h, 108, 8, 0)              /* uid */
    tar_put_octal(h, 116, 8, 0)              /* gid */
    tar_put_octal(h, 124, 12, size)          /* 大小 */
    tar_put_octal(h, 136, 12, 0)             /* mtime */
    h.setUint8(156, 48)                      /* typeflag '0'：普通文件 */
    /* magic "ustar" + NUL + 版本 "00" */
    var magic = "ustar"
    var m = 0
    while m < 5 {
        h.setUint8(257 + m, magic.charCodeAt(m))
        m += 1
    }
    h.setUint8(262, 0)
    h.setUint8(263, 48)
    h.setUint8(264, 48)
    /* 校验和：148..155 先置空格，再求全头字节和 */
    var c = 148
    while c < 156 {
        h.setUint8(c, 32)
        c += 1
    }
    var sum = 0
    var j = 0
    while j < 512 {
        sum += h.getUint8(j)
        j += 1
    }
    tar_put_octal(h, 148, 7, sum)
    h.setUint8(155, 32)
    return h.bytes()
}

export class TarWriter {
    var out: Buffer

    init() {
        this.out = new Buffer()
    }

    push(name: string, data: byte[]) {
        var n = 0
        if data != nil {
            n = data.length
        }
        var h = tar_header(name, n)
        this.out.writeBytes(h)
        if n > 0 {
            this.out.writeBytes(data)
        }
        var pad = (512 - (n % 512)) % 512
        var k = 0
        while k < pad {
            this.out.writeUint8(0)
            k += 1
        }
    }

    bytes(): byte[] {
        var out = new Buffer()
        out.writeBytes(this.out.bytes())
        var k = 0
        while k < 1024 {
            out.writeUint8(0)
            k += 1
        }
        return out.bytes()
    }
}

export class TarReader {
    var data: byte[]

    init(bytes: byte[]) {
        this.data = bytes
    }

    /* 条目名列表 */
    entries(): Vector<string> {
        return tar_entries(this.data)
    }

    /* 读出条目；不存在返回空数组 */
    read(name: string): byte[] {
        return tar_read(this.data, name)
    }

    /* 是否存在 */
    has(name: string): bool {
        return tar_has(this.data, name)
    }
}

/* 读八进制字段（遇到 NUL/空格结束） */
function tar_read_octal(b: byte[], off: int, width: int): int {
    var v = 0
    var i = 0
    while i < width {
        var c = b[off + i] & 255
        if c == 0 || c == ' ' {
            break
        }
        if c < '0' || c > '7' {
            break
        }
        v = v * 8 + (c - 48)
        i += 1
    }
    return v
}

function tar_read_name(b: byte[], off: int): string {
    var buf = new Buffer()
    var i = 0
    while i < 100 {
        var c = b[off + i] & 255
        if c == 0 {
            break
        }
        buf.writeUint8(c)
        i += 1
    }
    return buf.text()
}

function tar_is_zero(b: byte[], off: int): bool {
    var i = 0
    while i < 512 {
        if (b[off + i] & 255) != 0 {
            return false
        }
        i += 1
    }
    return true
}

/* 条目名列表 */
export function tar_entries(b: byte[]): Vector<string> {
    var out: Vector<string> = []
    if b == nil {
        return out
    }
    var i = 0
    while i + 512 <= b.length {
        if tar_is_zero(b, i) {
            break
        }
        var name = tar_read_name(b, i)
        var size = tar_read_octal(b, i + 124, 12)
        if name.length > 0 {
            out.push(name)
        }
        i += 512 + (size + 511) / 512 * 512
    }
    return out
}

/* 读出条目；不存在返回空数组 */
export function tar_read(b: byte[], name: string): byte[] {
    if b == nil {
        return new byte[](0)
    }
    var i = 0
    while i + 512 <= b.length {
        if tar_is_zero(b, i) {
            break
        }
        var cur = tar_read_name(b, i)
        var size = tar_read_octal(b, i + 124, 12)
        if cur == name {
            var out = new byte[](size)
            var k = 0
            while k < size && i + 512 + k < b.length {
                out[k] = b[i + 512 + k] & 255
                k += 1
            }
            return out
        }
        i += 512 + (size + 511) / 512 * 512
    }
    return new byte[](0)
}

export function tar_has(b: byte[], name: string): bool {
    for nm in tar_entries(b) {
        if nm == name {
            return true
        }
    }
    return false
}
