// ============================================================================
// YI 标准库 —— compress
//
// 轻量无损压缩（平台无关，纯 YI 实现）：
//   comp_rleEncode / comp_rleDecode     游程编码（字节对：计数, 值）
//   comp_deflateStore                   生成 zlib 流（deflate 存储块，不压缩）
//   comp_zlibDecode                     解析 zlib 存储块流
//   comp_isZlib                         判断是否 zlib 头（0x78）
//
// 说明：deflate 存储块格式被 PNG/zip 兼容，image 的 PNG 编码直接复用。
// ============================================================================

/* 游程编码：每段输出 (count 1..255, value) 两个字节 */
export function comp_rleEncode(b: byte[]): byte[] {
    var buf = new Buffer()
    if b == nil {
        return buf.toArray()
    }
    var i = 0
    while i < b.length {
        var v = b[i] & 255
        var n = 1
        while i + n < b.length && n < 255 && (b[i + n] & 255) == v {
            n += 1
        }
        buf.writeUint8(n)
        buf.writeUint8(v)
        i += n
    }
    return buf.toArray()
}

export function comp_rleDecode(b: byte[]): byte[] {
    var buf = new Buffer()
    if b == nil {
        return buf.toArray()
    }
    var i = 0
    while i + 1 < b.length {
        var n = b[i] & 255
        var v = b[i + 1] & 255
        var k = 0
        while k < n {
            buf.writeUint8(v)
            k += 1
        }
        i += 2
    }
    return buf.toArray()
}

/* zlib 流（deflate 存储块）：头 0x78 0x01 + 块 + adler32（大端） */
export function comp_deflateStore(data: byte[]): byte[] {
    var buf = new Buffer()
    buf.writeUint8(120)
    buf.writeUint8(1)
    var n = 0
    if data != nil {
        n = data.length
    }
    var off = 0
    if n == 0 {
        /* 空数据：一个空的最终块 */
        buf.writeUint8(1)
        buf.writeUint8(0)
        buf.writeUint8(0)
        buf.writeUint8(255)
        buf.writeUint8(255)
    }
    while off < n {
        var len = n - off
        if len > 65535 {
            len = 65535
        }
        var final = off + len >= n
        if final {
            buf.writeUint8(1)
        } else {
            buf.writeUint8(0)
        }
        buf.writeUint8(len & 255)
        buf.writeUint8((len >> 8) & 255)
        var nlen = (~len) & 65535
        buf.writeUint8(nlen & 255)
        buf.writeUint8((nlen >> 8) & 255)
        var i = 0
        while i < len {
            buf.writeUint8(data[off + i] & 255)
            i += 1
        }
        off += len
    }
    var ad = crypto_adler32Bytes(data)
    buf.writeUint8((ad >> 24) & 255)
    buf.writeUint8((ad >> 16) & 255)
    buf.writeUint8((ad >> 8) & 255)
    buf.writeUint8(ad & 255)
    return buf.toArray()
}

/* 解析 zlib 流：仅支持存储块（BTYPE=0），遇到压缩块返回空数组 */
export function comp_zlibDecode(b: byte[]): byte[] {
    var out = new Buffer()
    if b == nil || b.length < 2 {
        return out.toArray()
    }
    var i = 2
    var done = false
    while i < b.length && !done {
        var head = b[i] & 255
        i += 1
        var final = (head & 1) != 0
        var btype = (head >> 1) & 3
        if btype != 0 {
            return new byte[](0)
        }
        if i + 3 >= b.length {
            break
        }
        var lo = b[i] & 255
        var hi = b[i + 1] & 255
        i += 4
        var len = lo + hi * 256
        var k = 0
        while k < len && i < b.length {
            out.writeUint8(b[i] & 255)
            i += 1
            k += 1
        }
        if final {
            done = true
        }
    }
    return out.toArray()
}

export function comp_isZlib(b: byte[]): bool {
    if b == nil || b.length < 2 {
        return false
    }
    return (b[0] & 255) == 120
}

/* 压缩率辅助：返回百分比文本 */
export function comp_ratioText(original: int, packed: int): string {
    if original <= 0 {
        return "0.00%"
    }
    return fmt_percent((float)packed / (float)original, 2)
}
