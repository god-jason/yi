// ============================================================================
// compiler / common —— 哈希工具（FNV-1a 32 位）
//
// 用途：
//   * 计算源文件内容哈希，作为编译缓存（.yac）是否命中的依据；
//   * 生成稳定的短符号后缀（例如泛型单态化后的名字摘要），避免符号名过长；
//   * 模块/接口布局签名。
//
// 为什么选 FNV-1a：
//   实现简单、无查表、对短文本（符号名）分布均匀，且不依赖目标平台字节序，
//   同一份源码在任何架构上得到同一个哈希 —— 这是自举可复现（不动点）的前提。
// ============================================================================

export const FNV_OFFSET_BASIS_32: int = 2166136261
export const FNV_PRIME_32: int = 16777619
export const FNV_MASK_32: int = 4294967295

/* 对 UTF-8 字节逐个做 FNV-1a。 */
export function fnv1a_bytes(data: byte[]): int {
    var hash = FNV_OFFSET_BASIS_32
    if data == nil {
        return hash
    }
    var index = 0
    var length = data.length
    while index < length {
        hash = hash ^ data[index]
        hash = (hash * FNV_PRIME_32) & FNV_MASK_32
        index += 1
    }
    return hash
}

/* 对字符串做 FNV-1a（按字节，与 fnv1a_bytes 结果一致）。 */
export function fnv1a_text(text: string): int {
    var hash = FNV_OFFSET_BASIS_32
    if text == nil {
        return hash
    }
    var index = 0
    var length = text.length
    while index < length {
        hash = hash ^ text.charCodeAt(index)
        hash = (hash * FNV_PRIME_32) & FNV_MASK_32
        index += 1
    }
    return hash
}

/* 把 32 位哈希渲染成固定 8 位小写十六进制，用于拼接符号名。 */
export function fnv1a_text_hex(text: string): string {
    return hex32(fnv1a_text(text))
}

export function hex32(value: int): string {
    var buffer = new Buffer()
    var shift = 28
    while shift >= 0 {
        var digit = (value >> shift) & 15
        if digit < 10 {
            buffer.writeUint8('0' + digit)
        } else {
            buffer.writeUint8('a' + digit - 10)
        }
        shift -= 4
    }
    return buffer.text()
}

/* 组合两个哈希（用于"父哈希 + 子项"的累积签名）。 */
export function fnv1a_combine(seed: int, value: int): int {
    var hash = seed ^ (value & FNV_MASK_32)
    hash = (hash * FNV_PRIME_32) & FNV_MASK_32
    return hash
}
