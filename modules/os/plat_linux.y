// ============================================================================
// YI 标准库 —— os/plat（Linux / 原始系统调用）
//
// 只放"最底层"的平台能力：
//   plat_init   无操作（终端按 UTF-8 字节流处理）
//   alloc/free  按块 mmap + 指针推进；free 不归还
//   write       1 write(fd, buf, n)
//   exit        231 exit_group
// 进程/时间/随机数在 sys_linux.y，命令行在 prog_linux.y，线程在 task_linux.y。
// ============================================================================

/* 堆状态（由 alloc 维护） */
export var g_arena_cur: int = 0
export var g_arena_end: int = 0

export function plat_init(): void {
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

export function alloc(n: int): int {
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

export function free(p: int): void {
    /* 只增不回收：编译器进程生命周期短，避免引入空闲链表 */
}

export function write(fd: int, buf: int, n: int): int {
    var f = fd
    if f < 0 {
        /* -10 → 0（stdin），-11 → 1（stdout），-12 → 2（stderr） */
        f = 0 - f - 10
    }
    var done = 0
    var left = n
    var p = buf
    while left > 0 {
        var w = rt_sys_call(1, f, p, left, 0, 0, 0)
        if w <= 0 {
            break
        }
        p = p + w
        left = left - w
        done += w
    }
    return done
}

/* 读标准输入：返回实际读到的字节数（0 = EOF） */
export function read(fd: int, buf: int, n: int): int {
    var f = fd
    if f < 0 {
        f = 0 - f - 10
    }
    return rt_sys_call(0, f, buf, n, 0, 0, 0)
}

export function exit(code: int): void {
    rt_sys_call(231, code, 0, 0, 0, 0, 0)
    /* exit_group 不返回；兜底死循环 */
    while 1 == 1 {
        rt_sys_call(231, code, 0, 0, 0, 0, 0)
    }
}

/* 无线程实现，分配器无需加锁 */
export function heap_lock(): void {
}

export function heap_unlock(): void {
}
