// ============================================================================
// YI 运行时（YI 语言实现）—— 裸内存接口
//
// 原 `Memory` 内建命名空间已删除，改由本文件提供 `rt_mem_*` 接口；
// 编译器把这些函数**直接内联成机器指令**（load/store/位模式转换），
// 因此这里的函数体只用于声明签名，运行期不会被调用。
//
//   rt_mem_load(base, off)         读 8 字节
//   rt_mem_load8(base, off)        读 1 字节（无符号）
//   rt_mem_store(base, off, v)     写 8 字节
//   rt_mem_store8(base, off, v)    写 1 字节
//   rt_mem_f64_bits(v)             浮点位模式 → 整数（位直通）
//   rt_mem_bits_f64(b)             整数位模式 → 浮点
//   rt_mem_as_string(v)            地址/句柄 → 字符串引用（位直通，不格式化）
//   rt_mem_ptr(v)                  任意 8 字节值（闭包 env/函数值）→ 整数
//   rt_mem_frame()                 当前帧指针（异常回溯用）
// ============================================================================

export function rt_mem_load(base: int, off: int): int {
    return 0
}

export function rt_mem_load8(base: int, off: int): int {
    return 0
}

export function rt_mem_store(base: int, off: int, v: int): void {
}

export function rt_mem_store8(base: int, off: int, v: int): void {
}

export function rt_mem_f64_bits(v: float): int {
    return 0
}

export function rt_mem_bits_f64(b: int): float {
    return 0.0
}

export function rt_mem_as_string(v: int): string {
    return nil
}

export function rt_mem_ptr(v: any): int {
    return 0
}

export function rt_mem_frame(): int {
    return 0
}
