// ============================================================================
// YI 运行时 —— 平台层（无操作系统 / bare metal / noabi）
//
// 与 plat_windows.y / plat_linux.y 同一套契约，但完全不依赖操作系统：
//   rt_plat_alloc   → 静态区间 bump 分配（默认 [8 MiB, 64 MiB)，可覆盖）
//   rt_plat_write   → 追加到内存输出缓冲（调试器/引导程序可读取）
//   rt_plat_exit    → 停机死循环（记录退出码）
//   rt_memcpy/memset/memcmp/strlen → 纯 YI 循环（不链接 libc）
// 入口桩不取 argc/argv：g_argc = g_argv = 0。
// ============================================================================

/* 堆区间：默认从 8 MiB 到 64 MiB；用户入口可先调 rt_none_set_heap 覆盖 */
export var g_none_heap: int = 8388608
export var g_none_heap_end: int = 67108864
/* 内存输出缓冲（print 的内容写到这里） */
export var g_none_out: int = 0
export var g_none_out_len: int = 0
export var g_none_out_cap: int = 0
export var g_none_exit_code: int = 0

/* 覆盖堆区间（必须在任何分配之前调用） */
export function rt_none_set_heap(start: int, end: int): void {
    g_none_heap = start
    g_none_heap_end = end
}

/* 输出缓冲的地址与字节数（供调试器/引导程序读取） */
export function rt_none_out_addr(): int {
    return g_none_out
}

export function rt_none_out_size(): int {
    return g_none_out_len
}

export function rt_none_exit_code(): int {
    return g_none_exit_code
}

export function rt_plat_init(): void {
}

/* 分配：16 字节对齐的 bump 分配；耗尽返回 0（由 rt_alloc 停机） */
export function rt_plat_alloc(n: int): int {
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

export function rt_plat_free(p: int): void {
}

/* 输出：追加到内存缓冲（首次 4 KiB，不足则翻倍） */
export function rt_plat_write(fd: int, buf: int, n: int): void {
    if n <= 0 {
        return
    }
    if g_none_out == 0 {
        g_none_out_cap = 4096
        g_none_out = rt_plat_alloc(g_none_out_cap)
        if g_none_out == 0 {
            return
        }
    }
    if g_none_out_len + n > g_none_out_cap {
        var nc = g_none_out_cap
        while nc < g_none_out_len + n {
            nc = nc * 2
        }
        var nb = rt_plat_alloc(nc)
        if nb == 0 {
            return
        }
        if g_none_out_len > 0 {
            rt_memcpy(nb, g_none_out, g_none_out_len)
        }
        g_none_out = nb
        g_none_out_cap = nc
    }
    rt_memcpy(g_none_out + g_none_out_len, buf, n)
    g_none_out_len = g_none_out_len + n
}

/* 停机：记录退出码后原地自旋（入口桩随后会 hlt） */
export function rt_plat_exit(code: int): void {
    g_none_exit_code = code
    while true {
        g_none_exit_code = code
    }
}

export function rt_plat_sleep(ms: int): void {
}

export function rt_plat_getpid(): int {
    return 0
}

/* 入口桩先调用 rt_set_args(0, 0)，这里把它们包成 {argc, argv} 指针 */
export function rt_args(): int {
    var pair = rt_alloc(16)
    rt_mem_store(pair, 0, g_argc)
    rt_mem_store(pair, 8, g_argv)
    return pair
}

/* ---------------------------------------------------------------- 内存原语 */

export function rt_memcpy(dst: int, src: int, n: int): int {
    var i = 0
    while i + 8 <= n {
        rt_mem_store(dst + i, 0, rt_mem_load(src + i, 0))
        i += 8
    }
    while i < n {
        rt_mem_store8(dst + i, 0, rt_mem_load8(src + i))
        i += 1
    }
    return dst
}

export function rt_memset(dst: int, v: int, n: int): int {
    var i = 0
    var b = v & 255
    var w = b
    w = w | (b << 8)
    w = w | (b << 16)
    w = w | (b << 24)
    w = w | (b << 32)
    w = w | (b << 40)
    w = w | (b << 48)
    w = w | (b << 56)
    while i + 8 <= n {
        rt_mem_store(dst + i, 0, w)
        i += 8
    }
    while i < n {
        rt_mem_store8(dst + i, 0, b)
        i += 1
    }
    return dst
}

export function rt_memcmp(a: int, b: int, n: int): int {
    var i = 0
    while i < n {
        var ca = rt_mem_load8(a + i)
        var cb = rt_mem_load8(b + i)
        if ca < cb {
            return -1
        }
        if ca > cb {
            return 1
        }
        i += 1
    }
    return 0
}

export function rt_strlen(s: int): int {
    var i = 0
    while rt_mem_load8(s, i) != 0 {
        i += 1
    }
    return i
}

/* ------------------------------------------------------------ 任务（同步退化） */
export function rt_task_spawn(thunk: int, ctx: int): int {
    if thunk != 0 {
        rt_invoke1(thunk, ctx)
    }
    return 0
}

export function rt_task_join(h: int): void {
}

/* ------------------------------------------------------- 堆分配锁
 * 这两个平台没有线程实现（thread_start 返回失败），分配器无需加锁。 */
export function rt_heap_lock(): void {
}

export function rt_heap_unlock(): void {
}
