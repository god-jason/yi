// ============================================================================
// YI 运行时（YI 语言实现）—— 内存
//
// 1) 裸内存读写直接用语言级指针语法（`*(Ptr<int>)(addr)` / `*(Ptr<byte>)(addr)`、
//    `&x` 取地址），不再经过编译器内建函数。字符串视图 `rt_mem_as_string`
//    （地址 → 字符串引用，位直通）仍由编译器内联成"原样传递"。
//
// 2) 内存原语 memcpy / memset / memcmp / strlen：纯 YI 实现（不依赖 C 库），
//    与 C 库同名同签名，8 字节一块搬运、尾字节逐字节。
//
// 3) 小工具：mem_put_num（十进制补零写进缓冲）、mem_ld32（读 C 结构体的
//    32 位有符号字段，localtime 等返回值解析用）。
//
// 4) 分配器：16 字节对齐 + size class 空闲链表复用。
//    每块布局：[16 字节头 base][payload]，返回 payload。
//      头 +0：size class 下标（-1 表示超大块，不回收）
//      头 +8：块标记（空闲时指向同类下一块）
//    取新内存走平台层 1MiB 整块（bump 指针上移）；rt_free 把块挂回对应 size
//    class 的空闲链表，下次同尺寸分配直接复用 —— ARC 能真正回收内存的基础。
// ============================================================================

import "os"

export function rt_mem_as_string(v: int): string {
    return nil
}

/* 浮点值的 64 位位模式（普通函数，用指针语法按存储重新解释）。
 * 只剩这一个名字：编译器源码 asm_*.y 写 .double 时要取位模式，而它们同时
 * 还要被 stage-0（bootstrap/by.exe，C 实现）编译，stage-0 把 rt_mem_f64_bits
 * 登记成内建直接内联（见 bootstrap/src/sema.c），名字不能变。
 * 新编译器不再把它当原语：这里是普通函数调用。
 * 反向转换（位模式 → 浮点）用 strconv.bits_f64。 */
export function rt_mem_f64_bits(f: float): int {
    var v: float = f
    var p: Ptr<int> = (Ptr<int>)&v
    return *p
}

/* 32 位单精度位模式 → 双精度值（按位重排，纯整数运算）。
 * float32 字段/数组元素在内存里只占 4 字节，读入 64 位槽后用它展开：
 * 编译器对 float32 的读写会调用本函数（写回时用下面的 f64_to_f32）。 */
export function f32_to_f64(b: int): float {
    var sign = (b >> 31) & 1
    var exp = (b >> 23) & 255
    var man = b & 8388607
    var bits = 0
    if exp == 0 {
        if man == 0 {
            bits = sign << 63
        } else {
            /* 次正规数：左移到位直到隐含位出现，指数随之下移 */
            var m = man
            var e = 0
            while (m & 8388608) == 0 {
                m = m << 1
                e += 1
            }
            bits = (sign << 63) | ((1023 - 126 - e) << 52) | ((m & 8388607) << 29)
        }
    } else if exp == 255 {
        /* inf / NaN：指数全 1，尾数左移到双精度尾数区 */
        bits = (sign << 63) | (2047 << 52) | (man << 29)
    } else {
        bits = (sign << 63) | ((exp - 127 + 1023) << 52) | (man << 29)
    }
    var v = bits
    var p: Ptr<float> = (Ptr<float>)&v
    return *p
}

/* 双精度值 → 32 位单精度位模式（尾数直接截断，不做舍入） */
export function f64_to_f32(v: float): int {
    var t = v
    var p: Ptr<int> = (Ptr<int>)&t
    var b = *p
    var sign = (b >> 63) & 1
    var exp = (b >> 52) & 2047
    var man = b & 4503599627370495
    if exp == 2047 {
        return (sign << 31) | (255 << 23) | (man >> 29)
    }
    if exp == 0 {
        return sign << 31
    }
    var e = exp - 1023 + 127
    if e <= 0 {
        return sign << 31
    }
    if e >= 255 {
        return (sign << 31) | (255 << 23)
    }
    return (sign << 31) | (e << 23) | (man >> 29)
}

/* ---------------------------------------------------------------- C 库同名原语 */

export function memcpy(dst: int, src: int, n: int): int {
    var i = 0
    while i + 8 <= n {
        *((Ptr<int>)((int)(dst + i) + 0)) = *((Ptr<int>)((int)(src + i) + 0))
        i += 8
    }
    while i < n {
        *((Ptr<byte>)((int)(dst + i) + 0)) = *((Ptr<byte>)((int)src + i))
        i += 1
    }
    return dst
}

export function memset(dst: int, v: int, n: int): int {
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
        *((Ptr<int>)((int)(dst + i) + 0)) = w
        i += 8
    }
    while i < n {
        *((Ptr<byte>)((int)(dst + i) + 0)) = b
        i += 1
    }
    return dst
}

export function memcmp(a: int, b: int, n: int): int {
    var i = 0
    while i < n {
        var ca = *((Ptr<byte>)((int)a + i))
        var cb = *((Ptr<byte>)((int)b + i))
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

export function strlen(s: int): int {
    var i = 0
    var c = *((Ptr<byte>)((int)s + i))
    while c != 0 {
        i += 1
        c = *((Ptr<byte>)((int)s + i))
    }
    return i
}

/* ---------------------------------------------------------------- 小工具 */

/* 两位/四位补零输出到缓冲：把 v 按 width 位十进制写进 buf[at..]，返回新位置 */
export function mem_put_num(buf: int, at: int, v: int, width: int): int {
    var p = at
    var div = 1
    var i = 1
    while i < width {
        div = div * 10
        i += 1
    }
    while div > 0 {
        var d = v / div
        *((Ptr<byte>)((int)buf + p)) = 48 + (d - (d / 10) * 10)
        p += 1
        v = v - d * div
        div = div / 10
    }
    return p
}

/* 读 32 位有符号字段（8 字节整读会带出相邻字段，C 结构体字段只占 4 字节） */
export function mem_ld32(p: int, off: int): int {
    var v = *((Ptr<int>)((int)p + off)) & 4294967295
    if v > 2147483647 {
        return v - 4294967296
    }
    return v
}

/* ---------------------------------------------------------------- 堆状态 */

export var g_heap_lo: int = 0
export var g_heap_hi: int = 0
export var g_bump: int = 0
export var g_bump_end: int = 0
export var g_live_bytes: int = 0
export var g_free_hits: int = 0
export var g_free_tab: int = 0
/* 内存统计（--leak-check / --memstat 用）：分配次数、累计字节、平台块 */
export var g_mem_calls: int = 0
export var g_mem_bytes: int = 0
export var g_mem_chunks: int = 0
export var g_mem_chunk_bytes: int = 0
export var g_mem_big: int = 0

/* 已分配块的头部标记（"YIOBLK"）：释放时校验，挡住内部指针与重复释放 */
var RT_BLOCK_MAGIC: int = 0x59494F424C4B

/* 对象块的头部标记（"YIOOBJ"）：rt_new_object 分配的对象才带这个标记，
 * rt_retain/rt_release 据此拒绝装箱值、数据缓冲、内部指针等误传的指针。 */
export var RT_OBJ_MAGIC: int = 0x59494F424A4F

/* size class：16,32,...,65536（13 档） */
function rt_size_class(need: int): int {
    var sz = 16
    var cls = 0
    while sz < need && cls < 12 {
        sz = sz * 2
        cls += 1
    }
    if sz < need {
        return -1
    }
    return cls
}

function rt_class_size(cls: int): int {
    var sz = 16
    var i = 0
    while i < cls {
        sz = sz * 2
        i += 1
    }
    return sz
}

function rt_free_tab_init(): void {
    if g_free_tab != 0 {
        return
    }
    var t = os.alloc(8 * 16)
    if t == 0 {
        os.write_stdout("yi: out of memory\n")
        os.exit(2)
    }
    var i = 0
    while i < 16 {
        *((Ptr<int>)((int)t + (i * 8))) = 0
        i += 1
    }
    g_free_tab = t
}

/* 从平台取一个 1MiB 块（超大块按需取），返回块起点 */
function rt_new_chunk(sz: int): int {
    var blk = 1048576
    if sz > blk {
        blk = sz + 16
        g_mem_big += 1
    }
    var p = os.alloc(blk)
    if p == 0 {
        os.write_stdout("yi: out of memory\n")
        os.exit(2)
    }
    g_bump = p
    g_bump_end = p + blk
    g_mem_chunks += 1
    g_mem_chunk_bytes += blk
    if g_heap_lo == 0 || p < g_heap_lo {
        g_heap_lo = p
    }
    if p + blk > g_heap_hi {
        g_heap_hi = p + blk
    }
    return p
}

/* 存活直方图（按 size class）：排查"谁把堆吃光了"用。
 * [0..13) 是存活块数，[16..29) 是对应字节数。 */
var g_hist: int = 0

function rt_hist_add(cls: int, sz: int): void {
    if g_hist == 0 {
        g_hist = os.alloc(48 * 8)
        if g_hist == 0 {
            return
        }
        var i = 0
        while i < 48 {
            *((Ptr<int>)((int)g_hist + (i * 8))) = 0
            i += 1
        }
    }
    var slot = cls
    if slot < 0 {
        slot = 13
    }
    if slot > 13 {
        slot = 13
    }
    *((Ptr<int>)((int)g_hist + (slot * 8))) = *((Ptr<int>)((int)g_hist + (slot * 8))) + 1
    *((Ptr<int>)((int)g_hist + ((16 + slot) * 8))) =
        *((Ptr<int>)((int)g_hist + ((16 + slot) * 8))) + sz
}

function rt_hist_del(cls: int, sz: int): void {
    if g_hist == 0 {
        return
    }
    var slot = cls
    if slot < 0 {
        slot = 13
    }
    if slot > 13 {
        slot = 13
    }
    if *((Ptr<int>)((int)g_hist + (slot * 8))) > 0 {
        *((Ptr<int>)((int)g_hist + (slot * 8))) = *((Ptr<int>)((int)g_hist + (slot * 8))) - 1
    }
    if *((Ptr<int>)((int)g_hist + ((16 + slot) * 8))) >= sz {
        *((Ptr<int>)((int)g_hist + ((16 + slot) * 8))) =
            *((Ptr<int>)((int)g_hist + ((16 + slot) * 8))) - sz
    }
}

export function rt_mem_hist(): void {
    if g_hist == 0 {
        os.write_stdout("[hist] 无记录\n")
        return
    }
    var sz = 16
    var i = 0
    while i < 13 {
        var n = *((Ptr<int>)((int)g_hist + (i * 8)))
        var b = *((Ptr<int>)((int)g_hist + ((16 + i) * 8)))
        if n > 0 {
            os.write_stdout("[hist] " + (string)sz + "B x " + (string)n + " = " +
                            (string)(b / 1024) + " MB\n")
        }
        sz = sz * 2
        i += 1
    }
    var big = *((Ptr<int>)((int)g_hist + (13 * 8)))
    var bigb = *((Ptr<int>)((int)g_hist + ((16 + 13) * 8)))
    if big > 0 {
        os.write_stdout("[hist] >64KiB x " + (string)big + " = " +
                        (string)(bigb / 1024) + " MB\n")
    }
}

export function rt_alloc(n: int): int {
    var need = (n + 15) & (0 - 16)
    if need < 16 {
        need = 16
    }
    os.heap_lock()
    rt_free_tab_init()
    /* 块总长 = 16 字节头 + payload，size class 必须按总长选，
     * 否则下一块的块头会压掉本块 payload 的尾部 16 字节。 */
    var total = need + 16
    var cls = rt_size_class(total)
    var base = 0
    if cls >= 0 {
        var sz = rt_class_size(cls)
        rt_hist_add(cls, sz)
        var head = *((Ptr<int>)((int)g_free_tab + (cls * 8)))
        if head != 0 {
            base = head
            *((Ptr<int>)((int)g_free_tab + (cls * 8))) = *((Ptr<int>)((int)base + 8))
            g_free_hits += 1
        } else {
            if g_bump == 0 || g_bump + sz > g_bump_end {
                rt_new_chunk(sz)
            }
            base = g_bump
            g_bump = base + sz
        }
        *((Ptr<int>)((int)base + 0)) = cls
        g_live_bytes += sz
    } else {
        /* 超大块：单独向平台申请；长度记在旁表里，释放时归还平台层 */
        base = os.alloc(total)
        if base == 0 {
            os.write_stdout("yi: out of memory\n")
            os.exit(2)
        }
        *((Ptr<int>)((int)base + 0)) = -1
        rt_big_put(base, total)
        g_live_bytes += total
        g_big_live_bytes += total
        g_big_live_num += 1
        rt_hist_add(-1, total)
        g_mem_big += 1
        if g_heap_lo == 0 || base < g_heap_lo {
            g_heap_lo = base
        }
        if base + total > g_heap_hi {
            g_heap_hi = base + total
        }
    }
    /* 头 +8 写块标记：释放时校验，可挡住内部指针与重复释放 */
    *((Ptr<int>)((int)base + 8)) = RT_BLOCK_MAGIC
    g_mem_calls += 1
    g_mem_bytes += need
    if g_memleak != 0 {
        rt_leak_add(base)
    }
    os.heap_unlock()
    var p = base + 16
    memset(p, 0, need)
    return p
}

/* 当前存活字节数（KB）：只读计数器，不做泄漏扫描，可放心在阶段边界打点 */
export function rt_mem_live_kb(): int {
    return g_live_bytes / 1024
}

/* 平台块驻留量（MB）与累计分配次数：排查分配器碎片用 */
export function rt_mem_chunk_mb(): int {
    return g_mem_chunk_bytes / 1048576
}

export function rt_mem_calls(): int {
    return g_mem_calls
}

/* 诊断：超大块（>64KiB，直接走平台 malloc）的存活量与块数。
 * 这些块不进 size-class 空闲链表，最容易在 CS 堆里留下"已释放但未归还"的碎片。 */
export var g_big_live_bytes: int = 0
export var g_big_live_num: int = 0

export function rt_mem_diag(): void {
    os.write_stdout("[diag] 存活 " + (string)(g_live_bytes / 1024) + " KB / 平台块 " +
                    (string)g_mem_chunks + " 个 " + (string)(g_mem_chunk_bytes / 1048576) +
                    " MB / 超大块存活 " + (string)g_big_live_num + " 个 " +
                    (string)(g_big_live_bytes / 1048576) + " MB / 超大块累计 " +
                    (string)g_mem_big + " 次 / 分配 " +
                    (string)g_mem_calls + " 次\n")
}

/* 堆自检：msvcrt 的 _heapchk() 返回 -2（_HEAPOK）表示堆结构完好。
 * 只给自举调试用：在阶段边界调用它，就能定位"谁把堆写坏了"。
 * 注意：不能在 rt_alloc/rt_free 里调用——并行代码生成时其它线程可能正在
 * malloc 内部，_heapchk 会把这种瞬时状态误判成堆损坏。 */
extern function _heapchk(): int

export function rt_heap_check(): int {
    return _heapchk()
}

/* 内存使用报告：累计分配 + 当前存活 + 平台块占用 */
export function rt_mem_report(): void {
    /* 泄漏报告先做：它要扫的是"程序自己的"存活块，
     * 后面这些统计输出本身会产生临时字符串，不应混进去。 */
    rt_leak_report()
    var calls = g_mem_calls
    var bytes = g_mem_bytes
    var live = g_live_bytes
    var chunks = g_mem_chunks
    var chunkBytes = g_mem_chunk_bytes
    var avg = 0
    if calls > 0 {
        avg = bytes / calls
    }
    print("yi: [mem] 分配 " + (string)calls + " 次，累计 " + (string)(bytes / 1024) +
          " KB（平均 " + (string)avg + " 字节）")
    print("yi: [mem] 存活 " + (string)(live / 1024) + " KB，空闲复用 " +
          (string)g_free_hits + " 次")
    print("yi: [mem] 平台块 " + (string)chunks + " 个，驻留 " + (string)(chunkBytes / 1048576) +
          " MB，超 1MiB 大块 " + (string)g_mem_big + " 次")
    print("yi: [arc] 归零销毁 " + (string)g_arc_destroy + " 个对象，字段回收 " +
          (string)g_arc_fields + " 次")
}

/* 释放：size class 块挂回空闲链表复用；超大块按旁表记录的长度归还平台层 */
export function rt_free(p: int): void {
    if p == 0 || g_free_tab == 0 {
        return
    }
    var base = p - 16
    if base < g_heap_lo || base >= g_heap_hi + 65536 {
        return
    }
    var cls = *((Ptr<int>)((int)base + 0))
    if *((Ptr<int>)((int)base + 8)) != RT_BLOCK_MAGIC && *((Ptr<int>)((int)base + 8)) != RT_OBJ_MAGIC {
        return
    }
    /* 超大块（cls = -1）：以前直接丢弃，等于所有 >64KiB 缓冲永不回收 */
    if cls == -1 {
        os.heap_lock()
        var szb = rt_big_take(base)
        if szb > 0 {
            rt_hist_del(-1, szb)
            g_big_live_bytes -= szb
            g_big_live_num -= 1
            if g_live_bytes >= szb {
                g_live_bytes -= szb
            } else {
                g_live_bytes = 0
            }
            if g_memleak != 0 {
                rt_leak_del(base)
            }
            os.free(base)
        }
        os.heap_unlock()
        return
    }
    if cls < 0 || cls > 12 {
        return
    }
    var sz = rt_class_size(cls)
    os.heap_lock()
    rt_hist_del(cls, sz)
    *((Ptr<int>)((int)base + 8)) = *((Ptr<int>)((int)g_free_tab + (cls * 8)))
    *((Ptr<int>)((int)g_free_tab + (cls * 8))) = base
    if g_live_bytes >= sz {
        g_live_bytes -= sz
    } else {
        g_live_bytes = 0
    }
    if g_memleak != 0 {
        rt_leak_del(base)
    }
    os.heap_unlock()
}

/* -------------------------------------------------- 超大块登记表（base → 总长）
 * 块头只有 16 字节（+0 cls、+8 标记），放不下长度；超大块数量很少，
 * 用一张小旁表记下 base→total，释放时据此把整块还给平台层。
 * 表本身走平台内存，不经过 rt_alloc，避免递归。 */
var g_big_tab: int = 0
var g_big_cap: int = 0
var g_big_num: int = 0
var g_big_tomb: int = 0

function rt_big_rehash(oldTab: int, oldCap: int): void {
    var ncap = 64
    if oldCap > 0 {
        ncap = oldCap * 2
    }
    var t = os.alloc(ncap * 16)
    if t == 0 {
        os.write_stdout("yi: out of memory (big table)\n")
        os.exit(2)
    }
    memset(t, 0, ncap * 16)
    g_big_tab = t
    g_big_cap = ncap
    g_big_num = 0
    g_big_tomb = 0
    var i = 0
    while i < oldCap {
        var b = *((Ptr<int>)((int)oldTab + (i * 16)))
        if b > 0 {
            rt_big_put(b, *((Ptr<int>)((int)oldTab + (i * 16 + 8))))
        }
        i += 1
    }
}

function rt_big_put(base: int, sz: int): void {
    if g_big_cap == 0 || (g_big_num + g_big_tomb + 1) * 2 > g_big_cap {
        rt_big_rehash(g_big_tab, g_big_cap)
    }
    var mask = g_big_cap - 1
    var h = ((base >> 4) * 2654435761) & mask
    var i = 0
    while i < g_big_cap {
        var slot = (h + i) & mask
        var b = *((Ptr<int>)((int)g_big_tab + (slot * 16)))
        if b == 0 || b == -1 {
            if b == -1 {
                g_big_tomb -= 1
            }
            *((Ptr<int>)((int)g_big_tab + (slot * 16))) = base
            *((Ptr<int>)((int)g_big_tab + (slot * 16 + 8))) = sz
            g_big_num += 1
            return
        }
        i += 1
    }
}

/* 取走 base 的记录（返回总长；0 表示未登记，可能是重复释放） */
function rt_big_take(base: int): int {
    if g_big_cap == 0 {
        return 0
    }
    var mask = g_big_cap - 1
    var h = ((base >> 4) * 2654435761) & mask
    var i = 0
    while i < g_big_cap {
        var slot = (h + i) & mask
        var b = *((Ptr<int>)((int)g_big_tab + (slot * 16)))
        if b == 0 {
            return 0
        }
        if b == base {
            var sz = *((Ptr<int>)((int)g_big_tab + (slot * 16 + 8)))
            *((Ptr<int>)((int)g_big_tab + (slot * 16))) = -1
            *((Ptr<int>)((int)g_big_tab + (slot * 16 + 8))) = 0
            g_big_num -= 1
            g_big_tomb += 1
            return sz
        }
        i += 1
    }
    return 0
}

/* 超大块的总长（不摘除登记；0 表示不是本分配器的超大块） */
function rt_big_len(base: int): int {
    if g_big_cap == 0 {
        return 0
    }
    var mask = g_big_cap - 1
    var h = ((base >> 4) * 2654435761) & mask
    var i = 0
    while i < g_big_cap {
        var slot = (h + i) & mask
        var b = *((Ptr<int>)((int)g_big_tab + (slot * 16)))
        if b == 0 {
            return 0
        }
        if b == base {
            return *((Ptr<int>)((int)g_big_tab + (slot * 16 + 8)))
        }
        i += 1
    }
    return 0
}

/* 块可用载荷字节数：size class 块按档位算，超大块查旁表。
 * 返回 0 表示这个指针不是本分配器给出的块起点。 */
export function rt_block_payload(p: int): int {
    if p == 0 {
        return 0
    }
    var base = p - 16
    if base < g_heap_lo || base >= g_heap_hi + 65536 {
        return 0
    }
    var magic = *((Ptr<int>)((int)base + 8))
    if magic != RT_BLOCK_MAGIC && magic != RT_OBJ_MAGIC {
        return 0
    }
    var cls = *((Ptr<int>)((int)base + 0))
    if cls >= 0 && cls <= 12 {
        return rt_class_size(cls) - 16
    }
    if cls == -1 {
        var total = rt_big_len(base)
        if total > 16 {
            return total - 16
        }
    }
    return 0
}

/* 扩容：装得下就原地复用，装不下就搬到新块（拷贝旧载荷后归还旧块）。
 * 分配器统一后容器的数据缓冲也走这里，避免 CRT realloc 与运行时堆混用。 */
export function rt_realloc(p: int, n: int): int {
    if p == 0 {
        return rt_alloc(n)
    }
    var old_payload = rt_block_payload(p)
    if old_payload > 0 && old_payload >= n {
        return p
    }
    var q = rt_alloc(n)
    if q == 0 {
        return 0
    }
    if old_payload > 0 {
        memcpy(q, p, old_payload)
        rt_free(p)
    }
    return q
}

