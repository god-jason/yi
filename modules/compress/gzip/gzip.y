// ============================================================================
// YI 标准库 —— compress/gzip
//
// gzip 容器（RFC 1952）：10 字节头 + 裸 deflate 流 + CRC32 + 原始长度（小端）。
//   gzip_encode(data)            生成 .gz 字节
//   gzip_decode(gz)              解开（校验魔数；失败返回空数组）
//   is_gzip(data)                是否 gzip（1f 8b）
//
// 类封装：
//   var gw = new GzipWriter(); var gz = gw.encode(data)
//   var gr = new GzipReader(gz); gr.valid() / gr.size() / gr.decode()
//
// deflate 部分使用 compress/deflate 的动态 Huffman 压缩，产物能被 gunzip 解开。
// ============================================================================

import "compress"
import "crypto"
export function is_gzip(b: byte[]): bool {
    if b == nil || b.length < 2 {
        return false
    }
    return (b[0] & 255) == 31 && (b[1] & 255) == 139
}

export function gzip_encode(data: byte[]): byte[] {
    var out = new Buffer()
    var n = 0
    if data != nil {
        n = data.length
    }
    /* 固定头：魔数、deflate、无标志、mtime=0、XFL、OS=255(unknown) */
    out.writeUint8(31)
    out.writeUint8(139)
    out.writeUint8(8)
    out.writeUint8(0)
    out.writeUint32LE(0)
    out.writeUint8(0)
    out.writeUint8(255)
    var body = deflate_raw(data)
    if body.length > 0 {
        out.writeBytes(body)
    }
    var crc = 0
    if n > 0 {
        crc = crypto.crc32_bytes(data)
    }
    out.writeUint32LE(crc)
    out.writeUint32LE(n)
    return out.bytes()
}

export function gzip_decode(b: byte[]): byte[] {
    if !is_gzip(b) || b.length < 18 {
        return new byte[](0)
    }
    var flg = b[3] & 255
    var i = 10
    if (flg & 4) != 0 {
        /* FEXTRA：2 字节长度 + 数据 */
        if i + 1 >= b.length {
            return new byte[](0)
        }
        var xlen = (b[i] & 255) + (b[i + 1] & 255) * 256
        i += 2 + xlen
    }
    if (flg & 8) != 0 {
        /* FNAME：以 0 结尾 */
        while i < b.length && (b[i] & 255) != 0 {
            i += 1
        }
        i += 1
    }
    if (flg & 16) != 0 {
        /* FCOMMENT */
        while i < b.length && (b[i] & 255) != 0 {
            i += 1
        }
        i += 1
    }
    if (flg & 2) != 0 {
        i += 2
    }
    if i + 8 > b.length {
        return new byte[](0)
    }
    /* 只把 deflate 段交给 inflate（尾部 8 字节是 CRC 与长度） */
    var body = new byte[](b.length - i - 8)
    var k = 0
    while k < body.length {
        body[k] = b[i + k] & 255
        k += 1
    }
    return inflate_raw(body)
}

/* gzip 头里的原始长度（小端 4 字节，位于文件末尾 4 字节） */
export function gzip_size(b: byte[]): int {
    if b == nil || b.length < 4 {
        return 0
    }
    var i = b.length - 4
    return (b[i] & 255) + (b[i + 1] & 255) * 256 + (b[i + 2] & 255) * 65536 +
           (b[i + 3] & 255) * 16777216
}

export class GzipWriter {
    var pending: byte[] = nil

    init() {
        this.pending = nil
    }

    /* 把 data 压成 gzip 字节流 */
    encode(data: byte[]): byte[] {
        return gzip_encode(data)
    }

    /* 数据暂存后由 bytes() 生成（与 ZipWriter/TarWriter 写法对齐） */
    push(data: byte[]) {
        this.pending = data
    }

    bytes(): byte[] {
        return gzip_encode(this.pending)
    }
}

export class GzipReader {
    var data: byte[]

    init(bytes: byte[]) {
        this.data = bytes
    }

    /* 是否带 gzip 魔数 */
    valid(): bool {
        return is_gzip(this.data)
    }

    /* 解开 gzip 流（失败返回空数组） */
    decode(): byte[] {
        return gzip_decode(this.data)
    }

    /* 头部记录的原始长度 */
    size(): int {
        return gzip_size(this.data)
    }
}
