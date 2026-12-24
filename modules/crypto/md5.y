// ============================================================================
// YI 标准库 —— crypto/md5
//
// MD5 摘要（RFC 1321，纯 YI 实现，32 位运算统一 & 4294967295 截断）：
//   md5(text)           十六进制摘要
//   md5_bytes(bytes)    十六进制摘要
//   md5_raw(bytes)      原始 16 字节
// ============================================================================

import "bytes"

/* 32 位循环左移 */
function md5_rotl(x: int, c: int): int {
    return ((x << c) & 4294967295) | (x >> (32 - c))
}

/* 每轮左移位数（RFC 1321：每轮 4 个基数各重复 4 次） */
function md5_shifts(): Vector<int> {
    var s: Vector<int> = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
    ]
    return s
}

/* K[i] = floor(2^32 * abs(sin(i+1)))，标准常量表 */
function md5_k(): Vector<int> {
    var k: Vector<int> = [
        0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
        0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
        0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
        0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
        0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
        0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
        0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
        0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
        0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
        0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
        0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
        0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
        0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
        0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
        0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
        0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
    ]
    return k
}

/* 摘要原始 16 字节 */
export function md5_raw(data: byte[]): byte[] {
    var n = 0
    if data != nil {
        n = data.length
    }
    /* 补齐：0x80 + 0 到 56 (mod 64) + 8 字节小端位长 */
    var padLen = 56 - ((n + 1) % 64)
    if padLen <= 0 {
        padLen += 64
    }
    var msg = new Buffer()
    var i = 0
    while i < n {
        msg.writeUint8(data[i] & 255)
        i += 1
    }
    msg.writeUint8(128)
    var z = 0
    while z < padLen {
        msg.writeUint8(0)
        z += 1
    }
    var bits = n * 8
    var b0 = bits & 255
    var b1 = (bits >> 8) & 255
    var b2 = (bits >> 16) & 255
    var b3 = (bits >> 24) & 255
    msg.writeUint8(b0)
    msg.writeUint8(b1)
    msg.writeUint8(b2)
    msg.writeUint8(b3)
    msg.writeUint8(0)
    msg.writeUint8(0)
    msg.writeUint8(0)
    msg.writeUint8(0)
    var m = msg.bytes()

    var a0 = 0x67452301
    var b0s = 0xefcdab89
    var c0 = 0x98badcfe
    var d0 = 0x10325476
    var k = md5_k()
    var s = md5_shifts()

    var off = 0
    while off + 64 <= m.length {
        var w: Vector<int> = []
        var j = 0
        while j < 16 {
            var p = off + j * 4
            var wv = (m[p] & 255) + (m[p + 1] & 255) * 256 + (m[p + 2] & 255) * 65536 +
                     (m[p + 3] & 255) * 16777216
            w.push(wv)
            j += 1
        }
        var a = a0
        var b = b0s
        var c = c0
        var d = d0
        var r = 0
        while r < 64 {
            var f = 0
            var g = 0
            if r < 16 {
                f = (b & c) | ((~b) & d)
                g = r
            } else if r < 32 {
                f = (d & b) | ((~d) & c)
                g = (5 * r + 1) % 16
            } else if r < 48 {
                f = b ^ c ^ d
                g = (3 * r + 5) % 16
            } else {
                f = c ^ (b | (~d))
                g = (7 * r) % 16
            }
            f = f & 4294967295
            var tmp = d
            d = c
            c = b
            var sum = (a + f + k[r] + w[g]) & 4294967295
            b = (b + md5_rotl(sum, s[r])) & 4294967295
            a = tmp
            r += 1
        }
        a0 = (a0 + a) & 4294967295
        b0s = (b0s + b) & 4294967295
        c0 = (c0 + c) & 4294967295
        d0 = (d0 + d) & 4294967295
        off += 64
    }

    var out = new Buffer()
    var words: Vector<int> = [a0, b0s, c0, d0]
    for wv2 in words {
        out.writeUint8(wv2 & 255)
        out.writeUint8((wv2 >> 8) & 255)
        out.writeUint8((wv2 >> 16) & 255)
        out.writeUint8((wv2 >> 24) & 255)
    }
    return out.bytes()
}

export function md5_bytes(data: byte[]): string {
    return hex_encode_bytes(md5_raw(data))
}

export function md5(text: string): string {
    return md5_bytes(bytes.from(text))
}
