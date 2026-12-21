// ============================================================================
// YI 标准库 —— compress/deflate
//
// deflate 流读写，纯 YI 实现：
//   deflate_raw(data)      裸 deflate 流（存储块，BTYPE=0，无容器头）
//   inflate_raw(deflate)   解析裸 deflate 流（存储块）
//   deflate(data)          zlib 容器：0x78 0x01 + 裸流 + adler32
//   inflate(zlib)          解析 zlib 容器
//   is_zlib(data)          是否 zlib 头（0x78）
//
// 说明：存储块与 zlib/deflate 规范完全兼容（PNG / zip / gzip 都能用），
// 只是不做熵编码，压缩率等同于原样存放。
// ============================================================================

/* 裸 deflate 存储块流 */
export function deflate_raw(data: byte[]): byte[] {
    var buf = new Buffer()
    var n = 0
    if data != nil {
        n = data.length
    }
    var off = 0
    if n == 0 {
        buf.writeUint8(1)
        buf.writeUint8(0)
        buf.writeUint8(0)
        buf.writeUint8(255)
        buf.writeUint8(255)
        return buf.toArray()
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
    return buf.toArray()
}

/* 解析裸 deflate 流：仅支持存储块（BTYPE=0），遇到压缩块返回空数组 */
export function inflate_raw(b: byte[]): byte[] {
    var out = new Buffer()
    if b == nil {
        return out.toArray()
    }
    var i = 0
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

/* zlib 容器：头 0x78 0x01 + 裸流 + adler32（大端） */
export function deflate(data: byte[]): byte[] {
    var buf = new Buffer()
    buf.writeUint8(120)
    buf.writeUint8(1)
    var body = deflate_raw(data)
    buf.writeBytes(body.data, body.length)
    var ad = adler32_bytes(data)
    buf.writeUint8((ad >> 24) & 255)
    buf.writeUint8((ad >> 16) & 255)
    buf.writeUint8((ad >> 8) & 255)
    buf.writeUint8(ad & 255)
    return buf.toArray()
}

/* 解析 zlib 容器：跳过 2 字节头，按裸流解析 */
export function inflate(b: byte[]): byte[] {
    if b == nil || b.length < 2 {
        return new byte[](0)
    }
    var body = new byte[](b.length - 2)
    var i = 0
    while i < body.length {
        body[i] = b[i + 2] & 255
        i += 1
    }
    return inflate_raw(body)
}

export function is_zlib(b: byte[]): bool {
    if b == nil || b.length < 2 {
        return false
    }
    return (b[0] & 255) == 120
}
