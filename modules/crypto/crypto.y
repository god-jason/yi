// ============================================================================
// YI 标准库 —— crypto
//
// 常用校验和与摘要（平台无关，纯 YI 实现）：
//   crypto_crc32 / crypto_crc32Bytes      CRC-32（IEEE 802.3，PNG/zip 同款）
//   crypto_adler32 / crypto_adler32Bytes  Adler-32（zlib 校验）
//   crypto_fnv1a / crypto_fnv1aBytes      FNV-1a 32 位哈希
//   crypto_sha256 / crypto_sha256Bytes    SHA-256 十六进制摘要
//   crypto_sha256Raw                      SHA-256 原始 32 字节
//   crypto_hmacSha256 / ...Str            HMAC-SHA256（十六进制）
//   crypto_xorBytes / crypto_equalBytes   字节异或与定长比较
//
// 所有名字以 crypto_ 前缀；32 位运算统一用 & 4294967295 截断。
// ============================================================================

export function crypto_rotr(x: int, n: int): int {
    return ((x >> n) | (x << (32 - n))) & 4294967295
}

/* CRC-32：多项式 0xEDB88320（反转），初值/终值取反 */
export function crypto_crc32Bytes(b: byte[]): int {
    var crc = 4294967295
    if b == nil {
        return 0
    }
    var i = 0
    while i < b.length {
        crc = crc ^ (b[i] & 255)
        var k = 0
        while k < 8 {
            if (crc & 1) != 0 {
                crc = (crc >> 1) ^ 3988292384
            } else {
                crc = crc >> 1
            }
            k += 1
        }
        i += 1
    }
    return crc ^ 4294967295
}

export function crypto_crc32(s: string): int {
    return crypto_crc32Bytes(bytes_ofString(s))
}

/* Adler-32 */
export function crypto_adler32Bytes(b: byte[]): int {
    var a = 1
    var sum = 0
    if b == nil {
        return 1
    }
    var i = 0
    while i < b.length {
        a = (a + (b[i] & 255)) % 65521
        sum = (sum + a) % 65521
        i += 1
    }
    return (sum << 16) | a
}

export function crypto_adler32(s: string): int {
    return crypto_adler32Bytes(bytes_ofString(s))
}

/* FNV-1a 32 位 */
export function crypto_fnv1aBytes(b: byte[]): int {
    var h = 2166136261
    if b == nil {
        return h
    }
    var i = 0
    while i < b.length {
        h = ((h ^ (b[i] & 255)) * 16777619) & 4294967295
        i += 1
    }
    return h
}

export function crypto_fnv1a(s: string): int {
    return crypto_fnv1aBytes(bytes_ofString(s))
}

/* SHA-256 轮常量 K（前 64 个素数立方根小数部分前 32 位） */
export function crypto_sha256K(): Vector<int> {
    var k: Vector<int> = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
        0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
        0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
        0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
        0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
        0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
        0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
        0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
        0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]
    return k
}

/* 处理一个 64 字节分组，更新状态向量 hv（8 个 32 位字） */
export function crypto_sha256Block(data: byte[], off: int, k: Vector<int>, hv: Vector<int>): void {
    var w: Vector<int> = []
    var i = 0
    while i < 64 {
        w.add(0)
        i += 1
    }
    i = 0
    var o = off
    while i < 16 {
        w[i] = ((data[o] & 255) << 24) | ((data[o + 1] & 255) << 16) |
               ((data[o + 2] & 255) << 8) | (data[o + 3] & 255)
        o += 4
        i += 1
    }
    i = 16
    while i < 64 {
        var x15 = w[i - 15]
        var x2 = w[i - 2]
        var s0 = crypto_rotr(x15, 7) ^ crypto_rotr(x15, 18) ^ (x15 >> 3)
        var s1 = crypto_rotr(x2, 17) ^ crypto_rotr(x2, 19) ^ (x2 >> 10)
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 4294967295
        i += 1
    }
    var a = hv[0]
    var b = hv[1]
    var c = hv[2]
    var d = hv[3]
    var e = hv[4]
    var f = hv[5]
    var g = hv[6]
    var h = hv[7]
    var j = 0
    while j < 64 {
        var bigS1 = crypto_rotr(e, 6) ^ crypto_rotr(e, 11) ^ crypto_rotr(e, 25)
        var ch = (e & f) ^ ((~e & 4294967295) & g)
        var t1 = (h + bigS1 + ch + k[j] + w[j]) & 4294967295
        var bigS0 = crypto_rotr(a, 2) ^ crypto_rotr(a, 13) ^ crypto_rotr(a, 22)
        var maj = (a & b) ^ (a & c) ^ (b & c)
        var t2 = (bigS0 + maj) & 4294967295
        h = g
        g = f
        f = e
        e = (d + t1) & 4294967295
        d = c
        c = b
        b = a
        a = (t1 + t2) & 4294967295
        j += 1
    }
    hv[0] = (hv[0] + a) & 4294967295
    hv[1] = (hv[1] + b) & 4294967295
    hv[2] = (hv[2] + c) & 4294967295
    hv[3] = (hv[3] + d) & 4294967295
    hv[4] = (hv[4] + e) & 4294967295
    hv[5] = (hv[5] + f) & 4294967295
    hv[6] = (hv[6] + g) & 4294967295
    hv[7] = (hv[7] + h) & 4294967295
}

/* SHA-256 原始摘要（32 字节） */
export function crypto_sha256Raw(b: byte[]): byte[] {
    var data = b
    if data == nil {
        data = new byte[](0)
    }
    var n = data.length
    var buf = new Buffer()
    var i = 0
    while i < n {
        buf.writeUint8(data[i] & 255)
        i += 1
    }
    buf.writeUint8(128)
    while buf.length() % 64 != 56 {
        buf.writeUint8(0)
    }
    var bitLen = n * 8
    var sh = 56
    while sh >= 0 {
        buf.writeUint8((bitLen >> sh) & 255)
        sh -= 8
    }
    var msg = buf.toArray()
    var k = crypto_sha256K()
    var hv: Vector<int> = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ]
    var off = 0
    while off < msg.length {
        crypto_sha256Block(msg, off, k, hv)
        off += 64
    }
    var out = new byte[](32)
    var j = 0
    while j < 8 {
        var v = hv[j]
        out[j * 4] = (v >> 24) & 255
        out[j * 4 + 1] = (v >> 16) & 255
        out[j * 4 + 2] = (v >> 8) & 255
        out[j * 4 + 3] = v & 255
        j += 1
    }
    return out
}

/* SHA-256 十六进制摘要 */
export function crypto_sha256Bytes(b: byte[]): string {
    return bytes_toHex(crypto_sha256Raw(b))
}

export function crypto_sha256(s: string): string {
    return crypto_sha256Bytes(bytes_ofString(s))
}

/* HMAC-SHA256 原始摘要（32 字节） */
export function crypto_hmacSha256Raw(key: byte[], msg: byte[]): byte[] {
    var k = key
    if k == nil {
        k = new byte[](0)
    }
    if k.length > 64 {
        k = crypto_sha256Raw(k)
    }
    var ipad = new byte[](64)
    var opad = new byte[](64)
    var i = 0
    while i < 64 {
        var kb = 0
        if i < k.length {
            kb = k[i] & 255
        }
        ipad[i] = kb ^ 54
        opad[i] = kb ^ 92
        i += 1
    }
    var inner = crypto_sha256Raw(bytes_concat(ipad, msg))
    return crypto_sha256Raw(bytes_concat(opad, inner))
}

export function crypto_hmacSha256(key: string, msg: string): string {
    return bytes_toHex(crypto_hmacSha256Raw(bytes_ofString(key), bytes_ofString(msg)))
}

/* 字节异或（长度取较短者） */
export function crypto_xorBytes(a: byte[], b: byte[]): byte[] {
    if a == nil || b == nil {
        return new byte[](0)
    }
    var n = a.length
    if b.length < n {
        n = b.length
    }
    var out = new byte[](n)
    var i = 0
    while i < n {
        out[i] = (a[i] & 255) ^ (b[i] & 255)
        i += 1
    }
    return out
}

/* 常量时间比较（长度不同直接返回 false） */
export function crypto_equalBytes(a: byte[], b: byte[]): bool {
    if a == nil || b == nil {
        return a == nil && b == nil
    }
    if a.length != b.length {
        return false
    }
    var diff = 0
    var i = 0
    while i < a.length {
        diff = diff | ((a[i] & 255) ^ (b[i] & 255))
        i += 1
    }
    return diff == 0
}
