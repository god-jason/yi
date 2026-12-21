// ============================================================================
// YI 标准库 —— compress/rle
//
// 游程编码（纯 YI 实现，字节对：计数 1..255 + 值）：
//   rle_encode(data)   编码
//   rle_decode(data)   解码
//
// 适合连续重复字节较多的数据；其余场景用 deflate / gzip / zip / tar 子包。
// ============================================================================


/* 游程编码：每段输出 (count 1..255, value) 两个字节 */
export function rle_encode(b: byte[]): byte[] {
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

export function rle_decode(b: byte[]): byte[] {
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

/* 压缩率辅助：返回百分比文本 */
