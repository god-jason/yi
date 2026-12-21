// ============================================================================
// YI 标准库 —— compress/compress
//
// 轻量工具（平台无关，纯 YI 实现）：
//   rle_encode / rle_decode    游程编码（字节对：计数, 值）
//   ratio_text                 压缩率文本
//
// deflate / zip / gzip / tar 见同目录的 deflate.y / zip.y / gzip.y / tar.y。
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
export function ratio_text(original: int, packed: int): string {
    if original <= 0 {
        return "0.00%"
    }
    return num_percent((float)packed / (float)original, 2)
}
