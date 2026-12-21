// ============================================================================
// YI 标准库 —— crypto/crc
//
// 校验和与 32 位哈希（纯 YI 实现）：
//   crc32 / crc32_bytes     CRC-32（IEEE 802.3，PNG/zip/gzip 同款）
//   adler32 / adler32_bytes Adler-32（zlib 校验）
//   fnv1a / fnv1a_bytes     FNV-1a 32 位哈希
// ============================================================================

import "bytes"

/* CRC-32：多项式 0xEDB88320（反转），初值/终值取反 */
export function crc32_bytes(b: byte[]): int {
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

export function crc32(s: string): int {
    return crc32_bytes(bytes.from(s))
}

/* Adler-32 */
export function adler32_bytes(b: byte[]): int {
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

export function adler32(s: string): int {
    return adler32_bytes(bytes.from(s))
}

/* FNV-1a 32 位 */
export function fnv1a_bytes(b: byte[]): int {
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

export function fnv1a(s: string): int {
    return fnv1a_bytes(bytes.from(s))
}
