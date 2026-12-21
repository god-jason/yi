// ============================================================================
// YI 标准库 —— os/plat（无操作系统 / bare metal / noabi）
//
//   alloc           → 静态区间 bump 分配（默认 [8 MiB, 64 MiB)，可覆盖）
//   write           → 追加到内存输出缓冲（调试器/引导程序可读取）
//   exit            → 停机死循环（记录退出码）
// 进程/时间/随机数在 sys_none.y，命令行在 prog_none.y，线程在 task_none.y。
// ============================================================================

/* 堆区间：默认从 8 MiB 到 64 MiB；用户入口可先调 none_set_heap 覆盖 */
export var g_none_heap: int = 8388608
export var g_none_heap_end: int = 67108864
/* 内存输出缓冲（print 的内容写到这里） */
export var g_none_out: int = 0
export var g_none_out_len: int = 0
export var g_none_out_cap: int = 0
export var g_none_exit_code: int = 0

/* 覆盖堆区间（必须在任何分配之前调用） */
export function none_set_heap(start: int, end: int): void {
    g_none_heap = start
    g_none_heap_end = end
}

/* 输出缓冲的地址与字节数（供调试器/引导程序读取） */
export function none_out_addr(): int {
    return g_none_out
}

export function none_out_size(): int {
    return g_none_out_len
}

export function none_exit_code(): int {
    return g_none_exit_code
}

export function plat_init(): void {
}

/* 分配：16 字节对齐的 bump 分配；耗尽返回 0（由 rt_alloc 停机） */
export function alloc(n: int): int {
    var sz = (n + 15) & (0 - 16)
    if sz < 16 {
        sz = 16
    }
    var p = g_none_heap
    if p + sz > g_none_heap_end {
        return 0
    }
    g_none_heap = p + sz
    return p
}

export function free(p: int): void {
}

/* 输出：追加到内存缓冲（首次 4 KiB，不足则翻倍），返回追加的字节数 */
export function write(fd: int, buf: int, n: int): int {
    if n <= 0 {
        return 0
    }
    if g_none_out == 0 {
        g_none_out_cap = 4096
        g_none_out = alloc(g_none_out_cap)
        if g_none_out == 0 {
            return 0
        }
    }
    if g_none_out_len + n > g_none_out_cap {
        var nc = g_none_out_cap
        while nc < g_none_out_len + n {
            nc = nc * 2
        }
        var nb = alloc(nc)
        if nb == 0 {
            return 0
        }
        if g_none_out_len > 0 {
            memcpy(nb, g_none_out, g_none_out_len)
        }
        g_none_out = nb
        g_none_out_cap = nc
    }
    memcpy(g_none_out + g_none_out_len, buf, n)
    g_none_out_len = g_none_out_len + n
    return n
}

/* 裸机没有输入设备 */
export function read(fd: int, buf: int, n: int): int {
    return 0
}

/* 停机：记录退出码后原地自旋（入口桩随后会 hlt） */
export function exit(code: int): void {
    g_none_exit_code = code
    while true {
        g_none_exit_code = code
    }
}

export function heap_lock(): void {
}

export function heap_unlock(): void {
}
