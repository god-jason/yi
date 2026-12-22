// ============================================================================
// YI 运行时（YI 语言实现）—— 内存
//
// 1) 裸内存接口（原 `Memory` 内建已删除）：编译器把这些函数**直接内联成机器
//    指令**（load/store/位模式转换），函数体只用于声明签名，运行期不会被调用。
//      rt_mem_load(base, off)     读 8 字节
//      rt_mem_load8(base, off)    读 1 字节（无符号）
//      rt_mem_store(base, off, v) 写 8 字节
//      rt_mem_store8(base, off, v)写 1 字节
//      rt_mem_f64_bits(v) / rt_mem_bits_f64(b)   浮点位模式互转
//      rt_mem_as_string(v)        地址/句柄 → 字符串引用（位直通）
//      rt_mem_ptr(v)              任意 8 字节值（闭包 env/函数值）→ 整数
//      rt_mem_frame()             当前帧指针（异常回溯用）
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

/* ---------------------------------------------------------------- C 库同名原语 */

export function memcpy(dst: int, src: int, n: int): int {
    var i = 0
    while i + 8 <= n {
        rt_mem_store(dst + i, 0, rt_mem_load(src + i, 0))
        i += 8
    }
    while i < n {
        rt_mem_store8(dst + i, 0, rt_mem_load8(src, i))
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
        rt_mem_store(dst + i, 0, w)
        i += 8
    }
    while i < n {
        rt_mem_store8(dst + i, 0, b)
        i += 1
    }
    return dst
}

export function memcmp(a: int, b: int, n: int): int {
    var i = 0
    while i < n {
        var ca = rt_mem_load8(a, i)
        var cb = rt_mem_load8(b, i)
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
    var c = rt_mem_load8(s, i)
    while c != 0 {
        i += 1
        c = rt_mem_load8(s, i)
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
        rt_mem_store8(buf, p, 48 + (d - (d / 10) * 10))
        p += 1
        v = v - d * div
        div = div / 10
    }
    return p
}

/* 读 32 位有符号字段（rt_mem_load 是 8 字节读，C 结构体字段只占 4 字节） */
export function mem_ld32(p: int, off: int): int {
    var v = rt_mem_load(p, off) & 4294967295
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
        rt_mem_store(t, i * 8, 0)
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
        var head = rt_mem_load(g_free_tab, cls * 8)
        if head != 0 {
            base = head
            rt_mem_store(g_free_tab, cls * 8, rt_mem_load(base, 8))
            g_free_hits += 1
        } else {
            if g_bump == 0 || g_bump + sz > g_bump_end {
                rt_new_chunk(sz)
            }
            base = g_bump
            g_bump = base + sz
        }
        rt_mem_store(base, 0, cls)
        g_live_bytes += sz
    } else {
        /* 超大块：单独向平台申请；长度记在旁表里，释放时归还平台层 */
        base = os.alloc(total)
        if base == 0 {
            os.write_stdout("yi: out of memory\n")
            os.exit(2)
        }
        rt_mem_store(base, 0, -1)
        rt_big_put(base, total)
        g_live_bytes += total
        g_mem_big += 1
        if g_heap_lo == 0 || base < g_heap_lo {
            g_heap_lo = base
        }
        if base + total > g_heap_hi {
            g_heap_hi = base + total
        }
    }
    /* 头 +8 写块标记：释放时校验，可挡住内部指针与重复释放 */
    rt_mem_store(base, 8, RT_BLOCK_MAGIC)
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
    var cls = rt_mem_load(base, 0)
    if rt_mem_load(base, 8) != RT_BLOCK_MAGIC && rt_mem_load(base, 8) != RT_OBJ_MAGIC {
        return
    }
    /* 超大块（cls = -1）：以前直接丢弃，等于所有 >64KiB 缓冲永不回收 */
    if cls == -1 {
        os.heap_lock()
        var szb = rt_big_take(base)
        if szb > 0 {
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
    if g_arc_quar != 0 {
        /* 隔离模式（YI_ARC=quar）：把块填成 0xDD 且不放回空闲链表。
         * 用后释放会稳定读到垃圾值，便于复现和定位；只在排查时打开。 */
        var pz = 0
        while pz + 8 <= sz {
            rt_mem_store(p, pz, 0xDDDDDDDD)
            pz += 8
        }
        return
    }
    os.heap_lock()
    rt_mem_store(base, 8, rt_mem_load(g_free_tab, cls * 8))
    rt_mem_store(g_free_tab, cls * 8, base)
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
        var b = rt_mem_load(oldTab, i * 16)
        if b > 0 {
            rt_big_put(b, rt_mem_load(oldTab, i * 16 + 8))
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
        var b = rt_mem_load(g_big_tab, slot * 16)
        if b == 0 || b == -1 {
            if b == -1 {
                g_big_tomb -= 1
            }
            rt_mem_store(g_big_tab, slot * 16, base)
            rt_mem_store(g_big_tab, slot * 16 + 8, sz)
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
        var b = rt_mem_load(g_big_tab, slot * 16)
        if b == 0 {
            return 0
        }
        if b == base {
            var sz = rt_mem_load(g_big_tab, slot * 16 + 8)
            rt_mem_store(g_big_tab, slot * 16, -1)
            rt_mem_store(g_big_tab, slot * 16 + 8, 0)
            g_big_num -= 1
            g_big_tomb += 1
            return sz
        }
        i += 1
    }
    return 0
}
