// ============================================================================
// YI 标准库 —— crypto
//
// 公共字节工具（具体算法见同目录子包）：
//   crc.y      CRC-32 / Adler-32 / FNV-1a
//   sha256.y   SHA-256 / HMAC-SHA256
//   md5.y      MD5
//   base64.y   Base64 与十六进制编解码
//   tls.y      TLS 记录层与握手消息编解码
//
// 本文件提供：
//   rotr(x, n)              32 位循环右移
//   xor_bytes / equal_bytes 字节异或与定长比较
// ============================================================================

export function rotr(x: int, n: int): int {
    return ((x >> n) | (x << (32 - n))) & 4294967295
}

export function xor_bytes(a: byte[], b: byte[]): byte[] {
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
export function equal_bytes(a: byte[], b: byte[]): bool {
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
