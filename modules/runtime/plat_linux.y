// ============================================================================
// YI 运行时 —— 平台层（Linux / 原始系统调用）
//
// 不链接 libc：核心只通过本节的 rt_plat_* / rt_mem* 与内核交互，
// 全部经由 rt_sys_call（codegen 直接编码 syscall 指令）完成：
//     1   write(fd, buf, n)            35  nanosleep(req, rem)
//     9   mmap(...)                    39  getpid
//     231 exit_group(code)
// 分配器是"按块 mmap + 指针推进"的简单堆：free 不回收（编译器自身够用）。
// ============================================================================

/* 堆状态（由 rt_plat_alloc 维护） */
export var g_arena_cur: int = 0
export var g_arena_end: int = 0

/* 启动初始化：Linux 终端本身按字节流处理 UTF-8，无需切换代码页 */
export function rt_plat_init(): void {
    if g_arena_cur < 0 {
        g_arena_cur = 0
    }
}

/* mmap 一块 RW 匿名内存；失败返回 0 */
export function rt_linux_mmap(n: int): int {
    var len = n
    if len < 4096 {
        len = 4096
    }
    /* mmap(addr=0, len, prot=RW, flags=MAP_PRIVATE|MAP_ANONYMOUS, fd=-1, off=0) */
    var p = rt_sys_call(9, 0, len, 3, 34, 0 - 1, 0)
    if p < 0 {
        return 0
    }
    return p
}

export function rt_plat_alloc(n: int): int {
    var sz = n
    if sz < 16 {
        sz = 16
    }
    /* 16 字节对齐 */
    sz = ((sz + 15) / 16) * 16
    if g_arena_cur == 0 || g_arena_cur + sz > g_arena_end {
        var chunk = 1048576
        if sz + 4096 > chunk {
            chunk = sz + 4096
        }
        chunk = ((chunk + 4095) / 4096) * 4096
        var base = rt_linux_mmap(chunk)
        if base == 0 {
            return 0
        }
        g_arena_cur = base
        g_arena_end = base + chunk
    }
    var p = g_arena_cur
    g_arena_cur = p + sz
    return p
}

export function rt_plat_free(p: int): void {
    /* 只增不回收：编译器进程生命周期短，避免引入空闲链表 */
}

export function rt_plat_write(fd: int, buf: int, n: int): void {
    var f = fd
    if f < 0 {
        /* -11 → 1（stdout），-12 → 2（stderr） */
        f = 0 - f - 10
    }
    var left = n
    var p = buf
    while left > 0 {
        var w = rt_sys_call(1, f, p, left, 0, 0, 0)
        if w <= 0 {
            return
        }
        p = p + w
        left = left - w
    }
}

export function rt_plat_exit(code: int): void {
    rt_sys_call(231, code, 0, 0, 0, 0, 0)
    /* exit_group 不返回；兜底死循环 */
    while 1 == 1 {
        rt_sys_call(231, code, 0, 0, 0, 0, 0)
    }
}

export function rt_plat_sleep(ms: int): void {
    var ts = rt_alloc(16)
    rt_mem_store(ts, 0, ms / 1000)
    rt_mem_store(ts, 8, (ms - (ms / 1000) * 1000) * 1000000)
    rt_sys_call(35, ts, 0, 0, 0, 0, 0)
}

export function rt_plat_getpid(): int {
    return rt_sys_call(39, 0, 0, 0, 0, 0, 0)
}

/* 入口桩先调用 rt_set_args(argc, argv)，这里把它们包成 {argc, argv} 指针 */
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
/* Linux 目标暂无线程实现（没有 libc/pthread，clone 需要 TLS/futex 同步），
 * 任务的入口在这里直接同步执行：await 语义正确，只是没有并行。 */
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
