// ============================================================================
// YI 标准库 —— os/plat（Windows / msvcrt + kernel32）
//
// 只放"最底层"的平台能力，其余按职责分文件：
//   plat_init              启动初始化（控制台切 UTF-8 代码页）
//   alloc / free           msvcrt malloc/free
//   write(fd, buf, n)      标准输出（GetStdHandle + WriteFile，不经 FILE*）
//   exit(code)             ExitProcess
//   heap_lock/unlock       多线程下的分配器互斥
// 进程/时间/随机数在 sys_windows.y，命令行在 prog_windows.y，线程在 task_windows.y。
// ============================================================================

extern function malloc(n: int): int
/* C 符号名 free 带 c_ 前缀声明：避开本包的 YI 函数 free */
extern function c_free(p: int): void
extern function GetStdHandle(kind: int): int
extern function WriteFile(h: int, buf: int, n: int, written: int, ov: int): int
extern function ReadFile(h: int, buf: int, n: int, read: int, ov: int): int
extern function ExitProcess(code: int): void
extern function SetConsoleOutputCP(cp: int): int
extern function SetConsoleCP(cp: int): int
extern function GetConsoleOutputCP(): int
extern function CreateMutexA(attr: int, owner: int, name: int): int
extern function ReleaseMutex(h: int): int

/* 堆分配锁的互斥量句柄（heap_mutex_init 中创建；0 表示未创建） */
export var g_heap_mutex: int = 0
/* WriteFile 的"已写字节数"缓冲区（首次写时建，避免每次输出都分配） */
var g_write_done: int = 0
/* ReadFile 的"已读字节数"缓冲区（同上） */
var g_read_done: int = 0

/* 启动初始化：把控制台输入/输出代码页切到 UTF-8（65001）。
 * 程序内部字符串一律 UTF-8，Windows 控制台默认 GBK，不切换就会乱码。 */
export function plat_init(): void {
    SetConsoleOutputCP(65001)
    SetConsoleCP(65001)
    /* 堆锁句柄不在这里建：单线程程序不需要加锁，见 heap_mutex_init */
}

export function alloc(n: int): int {
    return malloc(n)
}

export function free(p: int): void {
    c_free(p)
}

export function write(fd: int, buf: int, n: int): int {
    if n <= 0 {
        return 0
    }
    var h = GetStdHandle(fd)
    /* 已写字节数缓冲区只建一次：以前每次 write 都分配且不归还，
     * 每次输出都会漏一个堆块（--memleak 能直接看到）。 */
    if g_write_done == 0 {
        g_write_done = alloc(8)
        *((Ptr<int>)((int)g_write_done + 0)) = 0
    }
    *((Ptr<int>)((int)g_write_done + 0)) = 0
    WriteFile(h, buf, n, g_write_done, 0)
    return *((Ptr<int>)((int)g_write_done + 0))
}

/* 读标准输入：返回实际读到的字节数（0 = EOF/无输入） */
export function read(fd: int, buf: int, n: int): int {
    if n <= 0 {
        return 0
    }
    var h = GetStdHandle(fd)
    if g_read_done == 0 {
        g_read_done = alloc(8)
        *((Ptr<int>)((int)g_read_done + 0)) = 0
    }
    *((Ptr<int>)((int)g_read_done + 0)) = 0
    ReadFile(h, buf, n, g_read_done, 0)
    return *((Ptr<int>)((int)g_read_done + 0))
}

export function exit(code: int): void {
    ExitProcess(code)
}

/* ------------------------------------------------------- 堆分配锁
 * 多线程共享分配器：用进程内互斥量把 rt_alloc 串行化。
 * 句柄在"第一次真正起线程"时创建（此时仍是单线程，避免竞态）：单线程程序
 * 全程不加锁 —— 内核互斥量一次加解锁约 1~2 微秒，摊到每次 rt_alloc 上会让
 * 分配密集的程序慢 10 倍以上（基准 string/obj/hashstr 直接受影响）。 */
export function heap_mutex_init(): void {
    if g_heap_mutex == 0 {
        g_heap_mutex = CreateMutexA(0, 0, 0)
    }
}

export function heap_lock(): void {
    if g_heap_mutex == 0 {
        return
    }
    /* INFINITE = 0xFFFFFFFF */
    WaitForSingleObject(g_heap_mutex, 4294967295)
}

export function heap_unlock(): void {
    if g_heap_mutex == 0 {
        return
    }
    ReleaseMutex(g_heap_mutex)
}

/* heap_lock 用到的等待原语（也可由 task_windows.y 提供同名 extern） */
extern function WaitForSingleObject(h: int, ms: int): int
