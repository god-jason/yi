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

/* ---------------------------------------------------------------- 字符串 */

/* 新建指定长度的字符串对象（内容未初始化，末尾补 0）
 * 返回类型写作 string，避免调用点做 int→string 的数值转换；实际是对象指针。 */
export function rt_str_alloc(n: int): string {
    var o = new RtObj()
    o.kind = 1
    o.len = n
    o.data = rt_alloc(n + 1)
    Memory.store8(o.data, n, 0)
    return o
}

export function rt_str_from_cstr(p: int, n: int): string {
    var o = rt_str_alloc(n)
    if n > 0 {
        rt_memcpy(Memory.load(o, 48), p, n)
    }
    return o
}

export function rt_string_new_static(cstr: int): string {
    return rt_str_from_cstr(cstr, rt_strlen(cstr))
}

export function rt_string_new(cstr: int): string {
    return rt_str_from_cstr(cstr, rt_strlen(cstr))
}

export function rt_string_from_bool(v: int): string {
    if v != 0 {
        return "true"
    }
    return "false"
}

/* 十进制整数格式化（不依赖 printf）：一次分配字符串对象，
 * 数字从缓冲区尾部向前写，最后把数据指针前移到位（不再复制）。 */
export function rt_string_from_i64(v: int): string {
    var cap = 24
    var o = rt_str_alloc(cap)
    var d = Memory.load(o, 48)
    var neg = 0
    var x = v
    if x < 0 {
        neg = 1
        x = 0 - x
    }
    var pos = cap
    if x == 0 {
        pos -= 1
        Memory.store8(d, pos, 48)
    } else {
        while x > 0 {
            pos -= 1
            Memory.store8(d, pos, 48 + (x - (x / 10) * 10))
            x = x / 10
        }
        if neg == 1 {
            pos -= 1
            Memory.store8(d, pos, 45)
        }
    }
    Memory.store(o, 32, cap - pos)
    Memory.store(o, 48, d + pos)
    return o
}

/* 浮点格式化：自实现 %g 风格（6 位有效数字，去掉尾随 0） */
export function rt_string_from_f64(v: float): string {
    var buf = rt_alloc(64)
    var o = 0
    var x = v
    var neg = 0
    if x != x {
        return "nan"
    }
    if x < 0.0 {
        neg = 1
        x = 0.0 - x
    }
    if x > 1.0e308 {
        if neg == 1 {
            return "-inf"
        }
        return "inf"
    }
    if neg == 1 {
        Memory.store8(buf, o, 45)
        o += 1
    }
    if x == 0.0 {
        Memory.store8(buf, o, 48)
        o += 1
        return rt_str_from_cstr(buf, o)
    }
    /* 数量级：x = t * 10^k，t ∈ [1,10) */
    var k = 0
    var t = x
    while t >= 10.0 {
        t = t / 10.0
        k += 1
    }
    while t < 1.0 {
        t = t * 10.0
        k -= 1
    }
    /* 6 位有效数字（末位四舍五入） */
    var n = (int)(t * 100000.0 + 0.5)
    if n >= 1000000 {
        n = 100000
        k += 1
        t = t / 10.0
    }
    var dig = rt_alloc(8)
    var q = n
    var i = 5
    while i >= 0 {
        var d = q - (q / 10) * 10
        Memory.store8(dig, i, 48 + d)
        q = q / 10
        i -= 1
    }
    if k >= 6 || k < -4 {
        /* 科学计数法：d[.ffff]e±XX */
        Memory.store8(buf, o, Memory.load8(dig, 0))
        o += 1
        var last = 5
        while last > 0 {
            if Memory.load8(dig, last) != 48 {
                break
            }
            last -= 1
        }
        if last > 0 {
            Memory.store8(buf, o, 46)
            o += 1
            i = 1
            while i <= last {
                Memory.store8(buf, o, Memory.load8(dig, i))
                o += 1
                i += 1
            }
        }
        Memory.store8(buf, o, 101)
        o += 1
        if k < 0 {
            Memory.store8(buf, o, 45)
            o += 1
            k = 0 - k
        } else {
            Memory.store8(buf, o, 43)
            o += 1
        }
        var e2 = k
        if e2 < 10 {
            Memory.store8(buf, o, 48)
            o += 1
        }
        o = rt_put_num(buf, o, e2, 2)
        return rt_str_from_cstr(buf, o)
    }
    if k >= 0 {
        /* 定点：整数部分 k+1 位，其余为小数 */
        i = 0
        while i <= k {
            Memory.store8(buf, o, Memory.load8(dig, i))
            o += 1
            i += 1
        }
        var lastf = 5
        while lastf > k {
            if Memory.load8(dig, lastf) != 48 {
                break
            }
            lastf -= 1
        }
        if lastf > k {
            Memory.store8(buf, o, 46)
            o += 1
            i = k + 1
            while i <= lastf {
                Memory.store8(buf, o, Memory.load8(dig, i))
                o += 1
                i += 1
            }
        }
        return rt_str_from_cstr(buf, o)
    }
    /* 0.00ddd */
    Memory.store8(buf, o, 48)
    o += 1
    Memory.store8(buf, o, 46)
    o += 1
    var z = 0 - k - 1
    while z > 0 {
        Memory.store8(buf, o, 48)
        o += 1
        z -= 1
    }
    var lastz = 5
    while lastz > 0 {
        if Memory.load8(dig, lastz) != 48 {
            break
        }
        lastz -= 1
    }
    i = 0
    while i <= lastz {
        Memory.store8(buf, o, Memory.load8(dig, i))
        o += 1
        i += 1
    }
    return rt_str_from_cstr(buf, o)
}

export function rt_string_len(s: int): int {
    if s == 0 {
        return 0
    }
    return Memory.load(s, 32)
}

export function rt_string_is_empty(s: int): int {
    if rt_string_len(s) == 0 {
        return 1
    }
    return 0
}

export function rt_string_eq(a: int, b: int): int {
    if a == b {
        return 1
    }
    if a == 0 || b == 0 {
        return 0
    }
    var la = Memory.load(a, 32)
    var lb = Memory.load(b, 32)
    if la != lb {
        return 0
    }
    if la == 0 {
        return 1
    }
    if rt_memcmp(Memory.load(a, 48), Memory.load(b, 48), la) == 0 {
        return 1
    }
    return 0
}

export function rt_string_cmp(a: int, b: int): int {
    var la = rt_string_len(a)
    var lb = rt_string_len(b)
    var n = la
    if lb < n {
        n = lb
    }
    var i = 0
    while i < n {
        var ca = Memory.load8(Memory.load(a, 48), i)
        var cb = Memory.load8(Memory.load(b, 48), i)
        if ca < cb {
            return -1
        }
        if ca > cb {
            return 1
        }
        i += 1
    }
    if la < lb {
        return -1
    }
    if la > lb {
        return 1
    }
    return 0
}

export function rt_string_concat(a: int, b: int): string {
    var la = rt_string_len(a)
    var lb = rt_string_len(b)
    var o = rt_str_alloc(la + lb)
    var d = Memory.load(o, 48)
    if la > 0 {
        rt_memcpy(d, Memory.load(a, 48), la)
    }
    if lb > 0 {
        rt_memcpy(d + la, Memory.load(b, 48), lb)
    }
    return o
}

export function rt_string_at(s: int, i: int): int {
    var n = rt_string_len(s)
    if i < 0 || i >= n {
        return ""
    }
    return rt_string_substring(s, i, 1)
}

export function rt_string_char_code_at(s: int, i: int): int {
    var n = rt_string_len(s)
    if i < 0 || i >= n {
        return -1
    }
    return Memory.load8(Memory.load(s, 48), i)
}

/* 截取子串：返回类型写作 string（实际是字符串对象指针） */
export function rt_string_substring(s: int, start: int, len: int): string {
    var n = rt_string_len(s)
    var st = start
    if st < 0 {
        st = 0
    }
    if st > n {
        st = n
    }
    var ln = len
    if ln < 0 || st + ln > n {
        ln = n - st
    }
    var o = rt_str_alloc(ln)
    if ln > 0 {
        rt_memcpy(Memory.load(o, 48), Memory.load(s, 48) + st, ln)
    }
    return o
}

export function rt_string_index_of(s: int, sub: int): int {
    var n = rt_string_len(s)
    var m = rt_string_len(sub)
    if m == 0 {
        return 0
    }
    if m > n {
        return -1
    }
    var i = 0
    while i + m <= n {
        if rt_memcmp(Memory.load(s, 48) + i, Memory.load(sub, 48), m) == 0 {
            return i
        }
        i += 1
    }
    return -1
}

export function rt_string_contains(s: int, sub: int): int {
    if rt_string_index_of(s, sub) >= 0 {
        return 1
    }
    return 0
}

export function rt_string_starts_with(s: int, pre: int): int {
    var m = rt_string_len(pre)
    if m > rt_string_len(s) {
        return 0
    }
    if rt_memcmp(Memory.load(s, 48), Memory.load(pre, 48), m) == 0 {
        return 1
    }
    return 0
}

export function rt_string_ends_with(s: int, suf: int): int {
    var n = rt_string_len(s)
    var m = rt_string_len(suf)
    if m > n {
        return 0
    }
    if rt_memcmp(Memory.load(s, 48) + (n - m), Memory.load(suf, 48), m) == 0 {
        return 1
    }
    return 0
}

export function rt_string_trim(s: int): string {
    var n = rt_string_len(s)
    var d = Memory.load(s, 48)
    var a = 0
    while a < n {
        var c = Memory.load8(d, a)
        if c != 32 && c != 9 && c != 13 && c != 10 {
            break
        }
        a += 1
    }
    var b = n
    while b > a {
        var c2 = Memory.load8(d, b - 1)
        if c2 != 32 && c2 != 9 && c2 != 13 && c2 != 10 {
            break
        }
        b -= 1
    }
    return rt_string_substring(s, a, b - a)
}

export function rt_string_upper(s: int): string {
    var n = rt_string_len(s)
    var o = rt_str_alloc(n)
    var i = 0
    while i < n {
        var c = Memory.load8(Memory.load(s, 48), i)
        if c >= 97 && c <= 122 {
            c = c - 32
        }
        Memory.store8(Memory.load(o, 48), i, c)
        i += 1
    }
    return o
}

export function rt_string_lower(s: int): string {
    var n = rt_string_len(s)
    var o = rt_str_alloc(n)
    var i = 0
    while i < n {
        var c = Memory.load8(Memory.load(s, 48), i)
        if c >= 65 && c <= 90 {
            c = c + 32
        }
        Memory.store8(Memory.load(o, 48), i, c)
        i += 1
    }
    return o
}

export function rt_string_self(s: int): int {
    return s
}

export function rt_string_replace(s: int, from: int, to: int): string {
    var n = rt_string_len(s)
    var m = rt_string_len(from)
    if m == 0 {
        return s
    }
    var acc = ""
    var i = 0
    var last = 0
    while i + m <= n {
        if rt_memcmp(Memory.load(s, 48) + i, Memory.load(from, 48), m) == 0 {
            acc = rt_string_concat(acc, rt_string_substring(s, last, i - last))
            acc = rt_string_concat(acc, to)
            i += m
            last = i
        } else {
            i += 1
        }
    }
    acc = rt_string_concat(acc, rt_string_substring(s, last, n - last))
    return acc
}

/* 装箱值转字符串：按标签分派（泛型值拼接/打印用） */
export function rt_box_text(b: int): int {
    if b == 0 {
        return ""
    }
    var tag = Memory.load(b, 0)
    var v = Memory.load(b, 8)
    if tag == 5 {
        return v
    }
    if tag == 0 {
        return "nil"
    }
    if tag == 1 {
        return rt_string_from_bool(v)
    }
    if tag == 4 {
        return rt_string_from_f64(Memory.bitsF64(v))
    }
    return rt_string_from_i64(v)
}

/* 把字符串打包成 16 字节装箱值（运行时内部往泛型容器里放字符串用） */
export function rt_box_str(s: int): int {
    var b = rt_alloc(16)
    Memory.store(b, 0, 5)
    Memory.store(b, 8, s)
    return b
}

export function rt_string_split(s: string, sep: string): int {
    var arr = new Vector<string>()
    var n = rt_string_len(s)
    var m = rt_string_len(sep)
    if m == 0 {
        arr.add(rt_box_str(s))
        return arr
    }
    var i = 0
    var last = 0
    while i + m <= n {
        if rt_memcmp(Memory.load(s, 48) + i, Memory.load(sep, 48), m) == 0 {
            arr.add(rt_box_str(rt_string_substring(s, last, i - last)))
            i += m
            last = i
        } else {
            i += 1
        }
    }
    arr.add(rt_box_str(rt_string_substring(s, last, n - last)))
    return arr
}

/* 十进制解析（替代 strtoll） */
export function rt_parse_i64(p: int): int {
    var i = 0
    while 1 == 1 {
        var c = Memory.load8(p, i)
        if c == 32 || c == 9 || c == 10 || c == 13 {
            i += 1
        } else {
            break
        }
    }
    var neg = 0
    var c0 = Memory.load8(p, i)
    if c0 == 45 {
        neg = 1
        i += 1
    } else if c0 == 43 {
        i += 1
    }
    var r = 0
    while 1 == 1 {
        var c2 = Memory.load8(p, i)
        if c2 < 48 || c2 > 57 {
            break
        }
        r = r * 10 + (c2 - 48)
        i += 1
    }
    if neg == 1 {
        return 0 - r
    }
    return r
}

export function rt_string_to_int(s: int): int {
    if s == 0 {
        return 0
    }
    return rt_parse_i64(Memory.load(s, 48))
}

/* 十进制浮点解析（替代 atof）：[+-]ddd[.ddd][eE[+-]ddd] */
export function rt_parse_f64(p: int): float {
    var i = 0
    while 1 == 1 {
        var c = Memory.load8(p, i)
        if c == 32 || c == 9 || c == 10 || c == 13 {
            i += 1
        } else {
            break
        }
    }
    var neg = 0
    if Memory.load8(p, i) == 45 {
        neg = 1
        i += 1
    } else if Memory.load8(p, i) == 43 {
        i += 1
    }
    var v = 0.0
    var digits = 0
    while 1 == 1 {
        var c2 = Memory.load8(p, i)
        if c2 < 48 || c2 > 57 {
            break
        }
        v = v * 10.0 + (float)(c2 - 48)
        digits += 1
        i += 1
    }
    if Memory.load8(p, i) == 46 {
        i += 1
        var scale = 0.1
        while 1 == 1 {
            var c3 = Memory.load8(p, i)
            if c3 < 48 || c3 > 57 {
                break
            }
            v = v + (float)(c3 - 48) * scale
            scale = scale * 0.1
            digits += 1
            i += 1
        }
    }
    var e = Memory.load8(p, i)
    if digits > 0 && (e == 101 || e == 69) {
        i += 1
        var eneg = 0
        if Memory.load8(p, i) == 45 {
            eneg = 1
            i += 1
        } else if Memory.load8(p, i) == 43 {
            i += 1
        }
        var ev = 0
        while 1 == 1 {
            var c4 = Memory.load8(p, i)
            if c4 < 48 || c4 > 57 {
                break
            }
            if ev < 1000 {
                ev = ev * 10 + (c4 - 48)
            }
            i += 1
        }
        while ev > 0 {
            if eneg == 1 {
                v = v / 10.0
            } else {
                v = v * 10.0
            }
            ev -= 1
        }
    }
    if neg == 1 {
        if v == 0.0 {
            /* 负零：0.0 - 0.0 仍是 +0.0，用除以 -1 取得 -0.0（.double -0.0 依赖它） */
            return 0.0 / (0.0 - 1.0)
        }
        return 0.0 - v
    }
    return v
}

export function rt_string_to_float(s: int): float {
    if s == 0 {
        return 0.0
    }
    return rt_parse_f64(Memory.load(s, 48))
}

/* ---------------------------------------------------------------- 装箱 */

export function rt_box_tag(b: int): int {
    return Memory.load(b, 0)
}

export function rt_box_val(b: int): int {
    return Memory.load(b, 8)
}

export function rt_box_set(b: int, tag: int, v: int): void {
    Memory.store(b, 0, tag)
    Memory.store(b, 8, v)
}

export function rt_box_copy(dst: int, src: int): void {
    Memory.store(dst, 0, Memory.load(src, 0))
    Memory.store(dst, 8, Memory.load(src, 8))
}

export function rt_nil_box(): int {
    if g_nilbox == 0 {
        g_nilbox = rt_alloc(16)
        rt_box_set(g_nilbox, 0, 0)
    }
    return g_nilbox
}

/* 静态类型未知（any）时的装箱：按堆区间判断是否为对象指针 */
export function rt_box_auto(box: int, payload: int): void {
    if payload == 0 {
        rt_box_set(box, 0, 0)
        return
    }
    if payload >= g_heap_lo && payload < g_heap_hi && (payload - (payload / 8) * 8) == 0 {
        rt_box_set(box, 5, payload)
        return
    }
    rt_box_set(box, 2, payload)
}

/* ---------------------------------------------------------------- 对象模型 */

export function rt_new_object(desc: int): int {
    var sz = 32
    if desc != 0 {
        sz = Memory.load(desc, 24)
    }
    if sz < 24 {
        sz = 32
    }
    var p = rt_alloc(sz)
    Memory.store(p, 0, desc)
    Memory.store(p, 8, 1)
    Memory.store(p, 16, 0)
    return p
}

export function rt_retain(o: int): void {
}

export function rt_release(o: int): void {
}

/* ---------------------------------------------------------------- 反射 / 元数据
 * @meta 标注的类型会生成元数据表（codegen 的 genMeta）：
 *   [0] 字段数  [8] 类型名(cstr)  [16] 字段表
 *   字段表每项 32 字节：[0] 名字(cstr) [8] 标签 [16] 元素标签 [24] 偏移
 * 类型描述符的 [64] 指向元数据表（未标 @meta 为 0）。
 * 标签：0 int 1 uint 2 float 3 bool 4 string 5 array 6 map 7 set 8 object 9 any */

/* C 字符串 → YI 字符串 */
export function rt_cstr_str(p: int): string {
    if p == 0 {
        return ""
    }
    return rt_str_from_cstr(p, rt_strlen(p))
}

/* 对象 → 元数据（没有 @meta 返回 0） */
export function rt_meta_of(obj: int): int {
    if obj == 0 {
        return 0
    }
    var d = Memory.load(obj, 0)
    if d == 0 {
        return 0
    }
    return Memory.load(d, 64)
}

export function rt_meta_count(m: int): int {
    if m == 0 {
        return 0
    }
    return Memory.load(m, 0)
}

export function rt_meta_name(m: int): string {
    if m == 0 {
        return ""
    }
    return rt_cstr_str(Memory.load(m, 8))
}

/* 第 i 个字段记录的地址（内部）；每项 40 字节：
 *   名字(cstr) / 标签 / 元素标签 / 元素2标签(Map 的值) / 偏移 */
function rt_meta_fld(m: int, i: int): int {
    if m == 0 {
        return 0
    }
    var n = Memory.load(m, 0)
    if i < 0 || i >= n {
        return 0
    }
    return Memory.load(m, 16) + i * 40
}

export function rt_meta_fieldName(m: int, i: int): string {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return ""
    }
    return rt_cstr_str(Memory.load(f, 0))
}

export function rt_meta_fieldTag(m: int, i: int): int {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 9
    }
    return Memory.load(f, 8)
}

export function rt_meta_fieldElem(m: int, i: int): int {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 9
    }
    return Memory.load(f, 16)
}

export function rt_meta_fieldElem2(m: int, i: int): int {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 9
    }
    return Memory.load(f, 24)
}

export function rt_meta_fieldOff(m: int, i: int): int {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 0
    }
    return Memory.load(f, 32)
}

/* 读字段原始 8 字节（引用类型得到指针，浮点得到位模式） */
export function rt_meta_get(obj: int, i: int): int {
    if obj == 0 {
        return 0
    }
    var m = rt_meta_of(obj)
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 0
    }
    return Memory.load(obj, Memory.load(f, 32))
}

export function rt_meta_set(obj: int, i: int, v: int): void {
    if obj == 0 {
        return
    }
    var m = rt_meta_of(obj)
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return
    }
    Memory.store(obj, Memory.load(f, 32), v)
}

/* 按名字找字段下标（找不到返回 -1） */
export function rt_meta_indexOf(m: int, name: string): int {
    if m == 0 {
        return -1
    }
    var n = Memory.load(m, 0)
    var i = 0
    while i < n {
        if rt_meta_fieldName(m, i) == name {
            return i
        }
        i += 1
    }
    return -1
}

/* 接口表查找：沿类型描述符的 parent 链找匹配的 iface id */
export function rt_itab(obj: int, ifaceId: int): int {
    if obj == 0 {
        return 0
    }
    var t = Memory.load(obj, 0)
    while t != 0 {
        var cnt = Memory.load(t, 40)
        var arr = Memory.load(t, 48)
        var i = 0
        while i < cnt {
            if Memory.load(arr, i * 16) == ifaceId {
                return Memory.load(arr, i * 16 + 8)
            }
            i += 1
        }
        t = Memory.load(t, 16)
    }
    return 0
}

/* 类型判定：对象描述符链上是否存在 desc（供 is / as 使用） */
export function rt_is_instance(obj: int, desc: int): int {
    if obj == 0 || desc == 0 {
        return 0
    }
    var t = Memory.load(obj, 0)
    var n = 0
    while t != 0 && n < 512 {
        if t == desc {
            return 1
        }
        t = Memory.load(t, 16)
        n += 1
    }
    return 0
}

export function rt_set_error_descs(a: int, b: int, c: int, d: int, e: int, f: int): void {
    g_err_runtime = a
    g_err_range = b
    g_err_type = c
    g_err_assert = d
    g_err_io = e
    g_err_overflow = f
}

/* 对象头里的类型描述符名字（用户类打印用） */
export function rt_type_name(o: int): int {
    var t = Memory.load(o, 0)
    if t == 0 {
        return 0
    }
    return Memory.load(t, 32)
}

/* ---------------------------------------------------------------- 打印 */

export function rt_print_str(s: int): void {
    rt_write_out(s)
}

/* 打印 C 字符串（运行时内部用） */
export function rt_print_cstr(p: int): void {
    rt_write(-11, p, rt_strlen(p))
}

export function rt_print_nl(): void {
    var nl = rt_alloc(1)
    Memory.store8(nl, 0, 10)
    rt_write(-11, nl, 1)
}

export function rt_print_value(box: int): void {
    rt_print_value_d(box, 0)
}

export function rt_print_value_d(box: int, depth: int): void {
    if box == 0 {
        rt_write_out("nil")
        return
    }
    var tag = Memory.load(box, 0)
    var v = Memory.load(box, 8)
    if tag == 0 {
        rt_write_out("nil")
        return
    }
    if tag == 1 {
        if v != 0 {
            rt_write_out("true")
        } else {
            rt_write_out("false")
        }
        return
    }
    if tag == 2 || tag == 3 {
        rt_print_str(rt_string_from_i64(v))
        return
    }
    if tag == 4 {
        var d = Memory.bitsF64(v)
        rt_print_str(rt_string_from_f64(d))
        return
    }
    if v == 0 {
        rt_write_out("nil")
        return
    }
    var kind = Memory.load(v, 24)
    if kind == 1 {
        rt_print_str(v)
        return
    }
    if kind == 2 {
        rt_write_out("[")
        var n = Memory.load(v, 32)
        var d2 = Memory.load(v, 48)
        var i = 0
        while i < n {
            if i > 0 {
                rt_write_out(", ")
            }
            rt_print_value_d(d2 + i * 16, depth + 1)
            i += 1
        }
        rt_write_out("]")
        return
    }
    if kind == 3 {
        rt_write_out("{")
        var c3 = Memory.load(v, 40)
        var d3 = Memory.load(v, 48)
        var first = 1
        var i3 = 0
        while i3 < c3 {
            if Memory.load(d3, i3 * 32) != -1 {
                if first == 0 {
                    rt_write_out(", ")
                }
                first = 0
                rt_print_value_d(d3 + i3 * 32, depth + 1)
                rt_write_out(": ")
                rt_print_value_d(d3 + i3 * 32 + 16, depth + 1)
            }
            i3 += 1
        }
        rt_write_out("}")
        return
    }
    if kind == 4 {
        rt_write_out("Set{")
        var c4 = Memory.load(v, 40)
        var d4 = Memory.load(v, 48)
        var first4 = 1
        var i4 = 0
        while i4 < c4 {
            if Memory.load(d4, i4 * 32) != -1 {
                if first4 == 0 {
                    rt_write_out(", ")
                }
                first4 = 0
                rt_print_value_d(d4 + i4 * 32, depth + 1)
            }
            i4 += 1
        }
        rt_write_out("}")
        return
    }
    if kind == 5 {
        rt_write_out("<Buffer len=")
        rt_print_str(rt_string_from_i64(Memory.load(v, 32)))
        rt_write_out(">")
        return
    }
    if kind == 7 {
        rt_write_out("<File>")
        return
    }
    if kind == 8 {
        var nm = Memory.load(v, 56)
        if nm != 0 {
            rt_print_cstr(nm)
        } else {
            rt_write_out("Error")
        }
        var msg = Memory.load(v, 32)
        if msg != 0 {
            rt_write_out("(")
            rt_print_str(msg)
            rt_write_out(")")
        }
        return
    }
    if kind == 9 {
        rt_write_out("<Event>")
        return
    }
    var tn = rt_type_name(v)
    rt_write_out("<")
    if tn != 0 {
        rt_print_cstr(tn)
    } else {
        rt_write_out("object")
    }
    rt_write_out(">")
}

/* ---------------------------------------------------------------- 断言 */

export function rt_panic(msg: int): void {
    rt_write_err("panic: ")
    if msg != 0 {
        rt_write_err(msg)
    }
    rt_write_err("\n")
    rt_plat_exit(2)
}

export function rt_assert(cond: int, msg: int): void {
    if cond != 0 {
        return
    }
    rt_write_err("assertion failed: ")
    if msg != 0 {
        rt_write_err(msg)
    }
    rt_write_err("\n")
    rt_plat_exit(1)
}

/* ---------------------------------------------------------------- 测试运行器 */

export function rt_test_begin(total: int): void {
    g_test_total = total
    g_test_done = 0
    rt_write_out("运行测试 ")
    rt_write_out(rt_string_from_i64(total))
    rt_write_out(" 个")
    rt_print_nl()
}

export function rt_test_step(): void {
    g_test_done += 1
    rt_write_out(".")
}

export function rt_test_end(): void {
    rt_print_nl()
    rt_write_out("通过 ")
    rt_write_out(rt_string_from_i64(g_test_done))
    rt_write_out(" 个测试")
    rt_print_nl()
}

/* ---------------------------------------------------------------- 启动 */

export function rt_set_args(argc: int, argv: int): void {
    g_argc = argc
    g_argv = argv
}

/* 入口桩调用：解析命令行并返回 {argc, argv} 指针
 * 平台差异：Windows 解析 GetCommandLineA（rt_plat_windows.y），
 *           Linux 直接使用入口桩通过 rt_set_args 传入的 argc/argv。 */

export function rt_os_argc(): int {
    return g_argc
}

export function rt_os_argv(i: int): int {
    if i < 0 || i >= g_argc {
        return ""
    }
    return rt_string_new_static(Memory.load(g_argv, i * 8))
}
