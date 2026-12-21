// ============================================================================
// YI 运行时 —— 平台层（Windows / msvcrt + kernel32）
//
// 核心只通过本节定义的 rt_plat_* / rt_mem* 与系统交互：
//   rt_plat_alloc/free     msvcrt malloc/free
//   rt_plat_write          标准输出（GetStdHandle + WriteFile，不经 FILE*）
//   rt_plat_exit           ExitProcess
//   rt_plat_sleep          Sleep
//   rt_plat_getpid         GetCurrentProcessId
//   rt_plat_args           解析 GetCommandLineA 得到 {argc, argv}
//   rt_memcpy/rt_memset/rt_memcmp/rt_strlen  msvcrt 同名导出
// 这些符号由自研链接器按 DLL 导入解析（msvcrt.dll / kernel32.dll）。
// ============================================================================

extern function malloc(n: int): int
extern function free(p: int): void
extern function memcpy(dst: int, src: int, n: int): int
extern function memset(dst: int, v: int, n: int): int
extern function memcmp(a: int, b: int, n: int): int
extern function strlen(s: int): int
extern function GetStdHandle(kind: int): int
extern function WriteFile(h: int, buf: int, n: int, written: int, ov: int): int
extern function GetCommandLineA(): int
extern function GetCurrentProcessId(): int
extern function ExitProcess(code: int): void
extern function Sleep(ms: int): void
extern function SetConsoleOutputCP(cp: int): int
extern function SetConsoleCP(cp: int): int
extern function GetConsoleOutputCP(): int
extern function CreateMutexA(attr: int, owner: int, name: int): int
extern function ReleaseMutex(h: int): int

/* 堆分配锁的互斥量句柄（rt_plat_init 中创建；0 表示未创建） */
export var g_heap_mutex: int = 0
/* WriteFile 的"已写字节数"缓冲区（首次写时建，避免每次输出都分配） */
var g_write_done: int = 0

/* 启动初始化：把控制台输入/输出代码页切到 UTF-8（65001）。
 * 程序内部字符串一律 UTF-8，Windows 控制台默认 GBK，不切换就会乱码。 */
export function rt_plat_init(): void {
    SetConsoleOutputCP(65001)
    SetConsoleCP(65001)
    /* 堆锁句柄不在这里建：单线程程序不需要加锁，见 rt_heap_mutex_init */
}

export function rt_plat_alloc(n: int): int {
    return malloc(n)
}

export function rt_plat_free(p: int): void {
    free(p)
}

export function rt_plat_write(fd: int, buf: int, n: int): void {
    var h = GetStdHandle(fd)
    /* 已写字节数缓冲区只建一次：以前每次 write 都 rt_alloc(8) 且不归还，
     * 每次输出都会漏一个堆块（--memleak 能直接看到）。 */
    if g_write_done == 0 {
        g_write_done = rt_plat_alloc(8)
        rt_mem_store(g_write_done, 0, 0)
    }
    WriteFile(h, buf, n, g_write_done, 0)
}

export function rt_plat_exit(code: int): void {
    ExitProcess(code)
}

export function rt_plat_sleep(ms: int): void {
    Sleep(ms)
}

export function rt_plat_getpid(): int {
    return GetCurrentProcessId()
}

/* 内存原语：直接转发 msvcrt，保持编译器自身的拷贝性能 */
export function rt_memcpy(dst: int, src: int, n: int): int {
    return memcpy(dst, src, n)
}

export function rt_memset(dst: int, v: int, n: int): int {
    return memset(dst, v, n)
}

export function rt_memcmp(a: int, b: int, n: int): int {
    return memcmp(a, b, n)
}

export function rt_strlen(s: int): int {
    return strlen(s)
}

/* 入口桩调用：解析命令行并返回 {argc, argv} 指针 */
export function rt_args(): int {
    /* 缓冲区按"超长命令行"预留：编译器一次会收到几十个源文件路径，
     * 以前 4096/512/62 的上限会截断参数（表现为 "-o 需要文件名"）。 */
    var cap = 65536
    var buf = rt_alloc(cap)
    var argv = rt_alloc(8192)
    var cmd = GetCommandLineA()
    var i = 0
    var k = 0
    while k < cap - 1 {
        var c = rt_mem_load8(cmd, i)
        if c == 0 {
            break
        }
        rt_mem_store8(buf, k, c)
        i += 1
        k += 1
    }
    rt_mem_store8(buf, k, 0)
    var n = 0
    i = 0
    while n < 1024 {
        while 1 == 1 {
            var cc = rt_mem_load8(buf, i)
            if cc == 32 || cc == 9 {
                i += 1
            } else {
                break
            }
        }
        if rt_mem_load8(buf, i) == 0 {
            break
        }
        var start = i
        if rt_mem_load8(buf, i) == 34 {
            i += 1
            start = i
            while 1 == 1 {
                var cq = rt_mem_load8(buf, i)
                if cq == 0 || cq == 34 {
                    break
                }
                i += 1
            }
        } else {
            while 1 == 1 {
                var cs = rt_mem_load8(buf, i)
                if cs == 0 || cs == 32 || cs == 9 {
                    break
                }
                i += 1
            }
        }
        rt_mem_store(argv, n * 8, buf + start)
        n += 1
        if rt_mem_load8(buf, i) != 0 {
            rt_mem_store8(buf, i, 0)
            i += 1
        }
    }
    rt_mem_store(argv, n * 8, 0)
    g_argc = n
    g_argv = argv
    var pair = rt_alloc(16)
    rt_mem_store(pair, 0, n)
    rt_mem_store(pair, 8, argv)
    return pair
}

/* ------------------------------------------------------------ 任务线程 */
/* async 任务：thunk 的签名是 (ctx: int): int，与线程过程 (LPVOID): DWORD 的
 * 寄存器约定一致（Win64 第 1 个整型实参都在 rcx），可直接作为线程入口。 */
extern function CreateThread(attr: int, stackSize: int, start: int, param: int,
                             flags: int, tidPtr: int): int
extern function WaitForSingleObject(h: int, ms: int): int
extern function CloseHandle(h: int): int

export function rt_task_spawn(thunk: int, ctx: int): int {
    if thunk == 0 {
        return 0
    }
    rt_heap_mutex_init()
    return CreateThread(0, 0, thunk, ctx, 0, 0)
}

/* 线程模块（modules/thread）的入口：
 * 线程体是闭包值（env 指针），由 rt_task_entry 以闭包方式调用。 */
export function rt_task_entry(env: int): int {
    rt_invoke0(env)
    return 0
}

export function rt_task_start(env: int): int {
    if env == 0 {
        return 0
    }
    rt_heap_mutex_init()
    return CreateThread(0, 0, rt_mem_fnaddr(rt_task_entry), env, 0, 0)
}

export function rt_task_join(h: int): void {
    if h == 0 {
        return
    }
    /* INFINITE = 0xFFFFFFFF */
    WaitForSingleObject(h, 4294967295)
    CloseHandle(h)
}

/* ------------------------------------------------------- 堆分配锁
 * 多线程共享 bump 分配器：用进程内互斥量把 rt_alloc 串行化。
 * 句柄在"第一次真正起线程"时创建（此时仍是单线程，避免竞态）：单线程程序
 * 全程不加锁 —— 内核互斥量一次加解锁约 1~2 微秒，摊到每次 rt_alloc 上会让
 * 分配密集的程序慢 10 倍以上（基准 string/obj/hashstr 直接受影响）。 */
export function rt_heap_mutex_init(): void {
    if g_heap_mutex == 0 {
        g_heap_mutex = CreateMutexA(0, 0, 0)
    }
}

export function rt_heap_lock(): void {
    if g_heap_mutex == 0 {
        return
    }
    /* INFINITE = 0xFFFFFFFF */
    WaitForSingleObject(g_heap_mutex, 4294967295)
}

export function rt_heap_unlock(): void {
    if g_heap_mutex == 0 {
        return
    }
    ReleaseMutex(g_heap_mutex)
}
