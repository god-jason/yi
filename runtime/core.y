// ============================================================================
// YI 运行时（YI 语言实现）—— 核心：内存、对象模型、字符串、打印、启动
//
// 设计说明：
//   正式编译器不再使用 bootstrap/ 里的 C 运行时。codegen 把内置类型/内置函数
//   的调用点映射为 _YI_F_rt_xxx 符号，由本目录的 YI 代码提供实现：
//     * 对象模型：24 字节对象头（type/rc/flags）+ 字段；接口表查找；
//     * 值装箱：yi_value = { tag, payload } 共 16 字节；
//     * 字符串 / 数组 / 映射 / 集合 / 缓冲 / 字节 / 事件 / 错误 全部在这里实现；
//     * 与系统交互只通过平台层（rt_plat_*，见 rt_plat_windows.y / rt_plat_linux.y）：
//       Windows 走 msvcrt/kernel32 导入，Linux 走 Sys.call 系统调用。
//
//   统一对象布局（RtObj，用固定偏移访问，避免每类一套结构）：
//     24 kind  1=字符串 2=Vector 3=Map 4=Set 5=Buffer 7=File 8=Error 9=Event
//     32 len   40 cap   48 data（数据指针） 56 aux（句柄/描述符/标志） 64 aux2
//
//   平台层契约（由 rt_plat_<os>.y 提供）：
//     rt_plat_alloc/rt_plat_free        堆分配
//     rt_plat_write(fd, buf, n)         写标准输出（fd -11 标准输出 / -12 标准错误）
//     rt_plat_exit(code)                进程退出
//     rt_plat_sleep(ms)                 睡眠
//     rt_plat_getpid()                  进程号
//     rt_plat_args()                    启动参数（入口桩调用）
//     rt_memcpy/rt_memset/rt_memcmp/rt_strlen  内存与 C 字符串原语
// ============================================================================

/* 统一运行时对象：所有内置类型共用一个布局 */
export class RtObj {
    var kind: int = 0
    var len: int = 0
    var cap: int = 0
    var data: int = 0
    var aux: int = 0
    var aux2: int = 0
}

/* 模块级状态（顶层全局变量：编译器为每个 var 生成 8 字节 .data 槽） */
export var g_heap_lo: int = 0
export var g_heap_hi: int = 0
export var g_bump: int = 0
export var g_bump_end: int = 0
export var g_argc: int = 0
export var g_argv: int = 0
export var g_nilbox: int = 0
export var g_test_total: int = 0
export var g_test_done: int = 0
export var g_err_runtime: int = 0
export var g_err_range: int = 0
export var g_err_type: int = 0
export var g_err_assert: int = 0
export var g_err_io: int = 0
export var g_err_overflow: int = 0
export var g_rand_seeded: int = 0
/* 异常处理链：当前 handler 帧地址 / 最近抛出的值（try/catch/finally 用） */
export var g_exc_top: int = 0
export var g_exc_val: int = 0
/* 内存统计（--leak-check / --memstat 用）：分配次数、累计字节、平台块 */
export var g_mem_calls: int = 0
export var g_mem_bytes: int = 0
export var g_mem_chunks: int = 0
export var g_mem_chunk_bytes: int = 0
export var g_mem_big: int = 0

/* ---------------------------------------------------------------- 内存分配 */

/* 启动初始化：由 codegen 生成的入口桩调用一次。
 * 具体动作在平台层（Windows 切 UTF-8 控制台代码页，Linux 为空操作）。 */
export function rt_init(): void {
    rt_plat_init()
}

/* 统一分配入口：bump 分配器（16 字节对齐）。
 *
 * 从平台层按 1MiB 整块取内存，块内只做"指针上移"，单次分配约 6 条指令；
 * 块用尽再取新块。YI 没有 GC，运行时的旧缓冲区不再归还（rt_free 为空操作），
 * 进程退出时由系统统一回收。这样把每次 malloc 的链锁/簿记开销降到零，
 * 是字符串/装箱密集程序的主要提速点。 */
export function rt_alloc(n: int): int {
    var sz = (n + 15) & (0 - 16)
    if sz < 16 {
        sz = 16
    }
    /* 多线程（async/thread）共享同一个 bump 分配器：分配必须串行化，
     * 否则两个线程会拿到重叠区间，导致字符串/缓冲区内容互相踩踏。
     * 平台层提供锁：Windows 是命名外的进程内互斥量，其它平台为空操作。 */
    rt_heap_lock()
    var p = g_bump
    if p == 0 || p + sz > g_bump_end {
        var blk = 1048576
        if sz > blk {
            blk = sz
            g_mem_big += 1
        }
        p = rt_plat_alloc(blk)
        if p == 0 {
            rt_write_out("yi: out of memory\n")
            rt_plat_exit(2)
        }
        g_bump = p
        g_bump_end = p + blk
        g_mem_chunks += 1
        g_mem_chunk_bytes += blk
        /* 记录堆区间，供装箱时判断"值是否为对象指针" */
        if g_heap_lo == 0 || p < g_heap_lo {
            g_heap_lo = p
        }
        if p + blk > g_heap_hi {
            g_heap_hi = p + blk
        }
    }
    g_bump = p + sz
    g_mem_calls += 1
    g_mem_bytes += sz
    rt_heap_unlock()
    return p
}

/* 内存使用报告：分配次数/字节 + 平台块占用（bump 分配器不回收，驻留即峰值）。
 * 由 --leak-check（目标程序退出前）或 --memstat（编译器自身结束前）触发。 */
export function rt_mem_report(): void {
    var calls = g_mem_calls
    var bytes = g_mem_bytes
    var chunks = g_mem_chunks
    var chunkBytes = g_mem_chunk_bytes
    var avg = 0
    if calls > 0 {
        avg = bytes / calls
    }
    print("yi: [mem] 分配 " + (string)calls + " 次，累计 " + (string)(bytes / 1024) +
          " KB（平均 " + (string)avg + " 字节）")
    print("yi: [mem] 平台块 " + (string)chunks + " 个，驻留 " + (string)(chunkBytes / 1048576) +
          " MB，超 1MiB 大块 " + (string)g_mem_big + " 次")
}

/* 释放：bump 分配器不回收内存，保持为空操作（接口保留给上层代码） */
/* 释放：bump 分配器不回收（进程退出由系统统一回收），保持空实现。
 * 调用方可以照常配对 rt_alloc/rt_free，将来若接入 GC 只需替换这里。 */
export function rt_free(p: int): void {
}

/* ------------------------------------------------------- 任务（async/await） */

/* 任务上下文：[0]=线程句柄 [8]=结果 [16+8*i]=第 i 个实参。
 * 线程入口与等待由平台层提供（rt_task_spawn / rt_task_join）：
 * Windows 上是真正的线程，无线程平台退化为同步执行。 */
export function rt_task_new(n: int): int {
    var ctx = rt_alloc(8 * (n + 2))
    Memory.store(ctx, 0, 0)
    Memory.store(ctx, 8, 0)
    return ctx
}

/* ---------------------------------------------------------------- 输出 */

export function rt_write(fd: int, buf: int, n: int): void {
    if n <= 0 {
        return
    }
    rt_plat_write(fd, buf, n)
}

/* 写 YI 字符串（对象）到指定流：-11=stdout，-12=stderr */
export function rt_write_str(fd: int, s: int): void {
    if s == 0 {
        return
    }
    rt_write(fd, Memory.load(s, 48), Memory.load(s, 32))
}

export function rt_write_out(s: int): void {
    rt_write_str(-11, s)
}

export function rt_write_err(s: int): void {
    rt_write_str(-12, s)
}

/* ------------------------------------------------------------ 其它运行时部分
 * 字符串 → rt_string.y    装箱值 → rt_box.y    对象模型/反射 → rt_obj.y
 * 打印     → rt_print.y   断言/测试 → rt_test.y */
