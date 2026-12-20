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
    /* runtime 文件的全局初始化器不参与入口初始化（写成 `var x: int = 0x...` 不生效），
     * 所以带初值的运行时变量必须在这里显式赋值 —— 否则块标记会退化成 0，
     * rt_free / rt_is_obj 的校验形同虚设，会把内部指针当块起点二次释放。 */
    RT_BLOCK_MAGIC = 0x59494F424C4B
    RT_OBJ_MAGIC = 0x59494F424F424A
    /* 逐点回收默认关闭：代码生成侧的归属规则已完整（写入方 retain、调用返回值
     * 接管、返回值移动语义），但编译器自身仍有个别借用值未记账的地方，归零即
     * 回收会在汇编阶段踩到悬垂指针（详见 compiler/README.md 的"ARC 现状"）。
     * 程序需要在退出前真正归还内存时，可以调用 Arc.beginTeardown() 打开。 */
    g_arc_free = 0
}

/* 空闲链表分配器（16 字节对齐，size class + 复用）
 *
 * 每块布局：[16 字节头 base][payload]，返回 payload。
 *   头 +0：size class 下标（-1 表示超大块，不回收）
 *   头 +8：空闲时指向同类下一块
 *
 * 取新内存仍走平台层 1MiB 整块（bump 指针上移），但 rt_free 会把块挂回
 * 对应 size class 的空闲链表，下次同尺寸分配直接复用 —— 这就是 ARC/GC
 * 能真正回收内存的基础。类表本身用平台内存分配，避免递归调用 rt_alloc。 */
export var g_live_bytes: int = 0
/* 归零后是否真正回收（1 = 回收）：由 rt_init 赋值，见 rt_init 的说明 */
export var g_arc_free: int = 0
export var g_free_hits: int = 0
export var g_free_tab: int = 0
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
    var t = rt_plat_alloc(8 * 16)
    if t == 0 {
        rt_write_out("yi: out of memory\n")
        rt_plat_exit(2)
    }
    var i = 0
    while i < 16 {
        Memory.store(t, i * 8, 0)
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
    var p = rt_plat_alloc(blk)
    if p == 0 {
        rt_write_out("yi: out of memory\n")
        rt_plat_exit(2)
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
    rt_heap_lock()
    rt_free_tab_init()
    /* 块总长 = 16 字节头 + payload，size class 必须按总长选，
     * 否则下一块的块头会压掉本块 payload 的尾部 16 字节。 */
    var total = need + 16
    var cls = rt_size_class(total)
    var base = 0
    if cls >= 0 {
        var sz = rt_class_size(cls)
        var head = Memory.load(g_free_tab, cls * 8)
        if head != 0 {
            base = head
            Memory.store(g_free_tab, cls * 8, Memory.load(base, 8))
            g_free_hits += 1
        } else {
            if g_bump == 0 || g_bump + sz > g_bump_end {
                rt_new_chunk(sz)
            }
            base = g_bump
            g_bump = base + sz
        }
        Memory.store(base, 0, cls)
        g_live_bytes += sz
    } else {
        /* 超大块：单独向平台申请；长度记在旁表里，释放时归还平台层 */
        base = rt_plat_alloc(total)
        if base == 0 {
            rt_write_out("yi: out of memory\n")
            rt_plat_exit(2)
        }
        Memory.store(base, 0, -1)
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
    Memory.store(base, 8, RT_BLOCK_MAGIC)
    g_mem_calls += 1
    g_mem_bytes += need
    if g_memleak != 0 {
        rt_leak_add(base)
    }
    rt_heap_unlock()
    var p = base + 16
    rt_memset(p, 0, need)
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
    var cls = Memory.load(base, 0)
    if Memory.load(base, 8) != RT_BLOCK_MAGIC && Memory.load(base, 8) != RT_OBJ_MAGIC {
        return
    }
    /* 超大块（cls = -1）：以前直接丢弃，等于所有 >64KiB 缓冲永不回收 */
    if cls == -1 {
        rt_heap_lock()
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
            rt_plat_free(base)
        }
        rt_heap_unlock()
        return
    }
    if cls < 0 || cls > 12 {
        return
    }
    var sz = rt_class_size(cls)
    rt_heap_lock()
    Memory.store(base, 8, Memory.load(g_free_tab, cls * 8))
    Memory.store(g_free_tab, cls * 8, base)
    if g_live_bytes >= sz {
        g_live_bytes -= sz
    } else {
        g_live_bytes = 0
    }
    if g_memleak != 0 {
        rt_leak_del(base)
    }
    rt_heap_unlock()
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
    var t = rt_plat_alloc(ncap * 16)
    if t == 0 {
        rt_write_out("yi: out of memory (big table)\n")
        rt_plat_exit(2)
    }
    rt_memset(t, 0, ncap * 16)
    g_big_tab = t
    g_big_cap = ncap
    g_big_num = 0
    g_big_tomb = 0
    var i = 0
    while i < oldCap {
        var b = Memory.load(oldTab, i * 16)
        if b > 0 {
            rt_big_put(b, Memory.load(oldTab, i * 16 + 8))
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
        var b = Memory.load(g_big_tab, slot * 16)
        if b == 0 || b == -1 {
            if b == -1 {
                g_big_tomb -= 1
            }
            Memory.store(g_big_tab, slot * 16, base)
            Memory.store(g_big_tab, slot * 16 + 8, sz)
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
        var b = Memory.load(g_big_tab, slot * 16)
        if b == 0 {
            return 0
        }
        if b == base {
            var sz = Memory.load(g_big_tab, slot * 16 + 8)
            Memory.store(g_big_tab, slot * 16, -1)
            Memory.store(g_big_tab, slot * 16 + 8, 0)
            g_big_num -= 1
            g_big_tomb += 1
            return sz
        }
        i += 1
    }
    return 0
}

/* ------------------------------------------------------- 泄漏检测（--memleak）
 * 开启后 rt_alloc/rt_free 维护一张"存活块"开放寻址哈希表（键 = 块头地址），
 * 退出时报告仍未释放的块数、字节、大小分布与对象类型分布。
 * 注意：只记 rt_alloc 分配的块；全局变量、静态缓存持有的对象也会计入
 * （它们仍然可达），因此判断泄漏看"数量是否随运行时长增长"。
 * 表本身用平台内存分配，不经过 rt_alloc，避免递归记账。 */

export var g_memleak: int = 0
var g_leak_tab: int = 0
var g_leak_cap: int = 0
var g_leak_num: int = 0
var g_leak_tomb: int = 0
var g_leak_dup: int = 0
var g_leak_miss: int = 0

/* 插入一个块地址（表内 0 = 空槽，-1 = 墓碑）。
 * 同一块只登记一次：重复登记会让"释放一次"后留下僵尸条目，
 * 报告里读到的是被复用的垃圾内容。 */
function rt_leak_put(base: int): void {
    var mask = g_leak_cap - 1
    var h = ((base >> 4) * 2654435761) & mask
    var i = 0
    var hole = -1
    while i < g_leak_cap {
        var slot = (h + i) & mask
        var v = Memory.load(g_leak_tab, slot * 8)
        if v == base {
            g_leak_dup += 1
            return
        }
        if v == 0 {
            if hole >= 0 {
                Memory.store(g_leak_tab, hole * 8, base)
                g_leak_tomb -= 1
            } else {
                Memory.store(g_leak_tab, slot * 8, base)
            }
            g_leak_num += 1
            return
        }
        if v == -1 && hole < 0 {
            hole = slot
        }
        i += 1
    }
    if hole >= 0 {
        Memory.store(g_leak_tab, hole * 8, base)
        g_leak_tomb -= 1
        g_leak_num += 1
    }
}

/* 扩容（容量翻倍）并重插旧表内容 */
function rt_leak_grow(): void {
    var ncap = 1024
    if g_leak_cap > 0 {
        ncap = g_leak_cap * 2
    }
    var t = rt_plat_alloc(ncap * 8)
    if t == 0 {
        rt_write_out("yi: out of memory (leak table)\n")
        rt_plat_exit(2)
    }
    rt_memset(t, 0, ncap * 8)
    var old = g_leak_tab
    var ocap = g_leak_cap
    g_leak_tab = t
    g_leak_cap = ncap
    g_leak_num = 0
    g_leak_tomb = 0
    var i = 0
    while i < ocap {
        var v = Memory.load(old, i * 8)
        if v != 0 && v != -1 {
            rt_leak_put(v)
        }
        i += 1
    }
}

function rt_leak_add(base: int): void {
    if (g_leak_num + g_leak_tomb + 1) * 2 > g_leak_cap {
        rt_leak_grow()
    }
    rt_leak_put(base)
}

function rt_leak_del(base: int): void {
    if g_leak_cap == 0 {
        return
    }
    var mask = g_leak_cap - 1
    var h = ((base >> 4) * 2654435761) & mask
    var i = 0
    while i < g_leak_cap {
        var slot = (h + i) & mask
        var v = Memory.load(g_leak_tab, slot * 8)
        if v == 0 {
            break
        }
        if v == base {
            Memory.store(g_leak_tab, slot * 8, -1)
            g_leak_num -= 1
            g_leak_tomb += 1
            return
        }
        i += 1
    }
    g_leak_miss += 1
}

/* codegen 在 --memleak 的入口桩里调用一次 */
export function rt_leak_enable(): void {
    g_memleak = 1
    if g_leak_cap == 0 {
        rt_leak_grow()
    }
}

/* 扫描当前存活块：st[0]=块数 st[1]=对象数 st[2]=字节 st[3]=超大块 st[4]=僵尸条目 */
function rt_leak_scan(st: int, clsCnt: int, kindCnt: int): void {
    var i = 0
    while i < 13 {
        Memory.store(clsCnt, i * 8, 0)
        i += 1
    }
    i = 0
    while i < 12 {
        Memory.store(kindCnt, i * 8, 0)
        i += 1
    }
    var blocks = 0
    var objs = 0
    var bytes = 0
    var big = 0
    var stale = 0
    var k = 0
    while k < g_leak_cap {
        var base = Memory.load(g_leak_tab, k * 8)
        if base != 0 && base != -1 {
            if base < g_heap_lo || base >= g_heap_hi {
                stale += 1
            } else {
                var magic = Memory.load(base, 8)
                if magic != RT_BLOCK_MAGIC && magic != RT_OBJ_MAGIC {
                    /* 僵尸条目：块已释放并被复用，不要再读块内内容 */
                    stale += 1
                } else {
                    blocks += 1
                    var cls = Memory.load(base, 0)
                    if cls >= 0 && cls < 13 {
                        bytes += rt_class_size(cls)
                        Memory.store(clsCnt, cls * 8, Memory.load(clsCnt, cls * 8) + 1)
                    } else {
                        big += 1
                    }
                    if magic == RT_OBJ_MAGIC {
                        objs += 1
                        /* 16 字节载荷容不下对象头（flags 在 +16），
                         * 这类小块（Box/字节缓冲）统一记 Raw。 */
                        var kd = 11
                        if cls >= 2 {
                            kd = Memory.load(base + 32, 0)
                            if kd < 0 || kd > 10 {
                                kd = 0
                            }
                        }
                        Memory.store(kindCnt, kd * 8, Memory.load(kindCnt, kd * 8) + 1)
                    }
                }
            }
        }
        k += 1
    }
    Memory.store(st, 0, blocks)
    Memory.store(st, 8, objs)
    Memory.store(st, 16, bytes)
    Memory.store(st, 24, big)
    Memory.store(st, 32, stale)
}

/* 启动基线：main 主体执行前（全局初始化之后）记一次。
 * 报告只统计基线之外仍在的块 —— 常驻的运行时对象与全局变量不算泄漏。 */
var g_leak_base: int = 0
var g_leak_base_st: int = 0
var g_leak_base_cls: int = 0
var g_leak_base_kind: int = 0

export function rt_leak_snapshot(): void {
    if g_memleak == 0 || g_leak_cap == 0 || g_leak_base_st != 0 {
        return
    }
    var st = rt_plat_alloc(8 * 5)
    var clsCnt = rt_plat_alloc(8 * 13)
    var kindCnt = rt_plat_alloc(8 * 12)
    rt_leak_scan(st, clsCnt, kindCnt)
    g_leak_base = Memory.load(st, 0)
    g_leak_base_st = st
    g_leak_base_cls = clsCnt
    g_leak_base_kind = kindCnt
}

/* -------------------------------------------------- 描述符登记表（--memleak 用）
 * 泄漏报告要打印"类名"，必须解引用对象 +0 的描述符。为了不去猜指针是否有效，
 * 这里把 rt_new_object 见过的描述符登记下来（只在 --memleak 时启用），
 * 报告里只解引用登记过的地址，避免野指针。 */
var g_desc_tab: int = 0
var g_desc_cap: int = 0
var g_desc_num: int = 0

function rt_desc_grow(): void {
    var ncap = 256
    if g_desc_cap > 0 {
        ncap = g_desc_cap * 2
    }
    var t = rt_plat_alloc(ncap * 8)
    if t == 0 {
        return
    }
    rt_memset(t, 0, ncap * 8)
    var old = g_desc_tab
    var ocap = g_desc_cap
    g_desc_tab = t
    g_desc_cap = ncap
    g_desc_num = 0
    var i = 0
    while i < ocap {
        var d = Memory.load(old, i * 8)
        if d != 0 {
            rt_desc_add(d)
        }
        i += 1
    }
}

export function rt_desc_add(d: int): void {
    if d == 0 {
        return
    }
    if g_desc_cap == 0 || (g_desc_num + 1) * 2 > g_desc_cap {
        rt_desc_grow()
    }
    if g_desc_cap == 0 {
        return
    }
    var mask = g_desc_cap - 1
    var h = ((d >> 4) * 2654435761) & mask
    var i = 0
    while i < g_desc_cap {
        var slot = (h + i) & mask
        var v = Memory.load(g_desc_tab, slot * 8)
        if v == 0 {
            Memory.store(g_desc_tab, slot * 8, d)
            g_desc_num += 1
            return
        }
        if v == d {
            return
        }
        i += 1
    }
}

function rt_desc_has(d: int): bool {
    if d == 0 || g_desc_cap == 0 {
        return false
    }
    var mask = g_desc_cap - 1
    var h = ((d >> 4) * 2654435761) & mask
    var i = 0
    while i < g_desc_cap {
        var v = Memory.load(g_desc_tab, ((h + i) & mask) * 8)
        if v == 0 {
            return false
        }
        if v == d {
            return true
        }
        i += 1
    }
    return false
}

/* 打印类名（描述符 +32 处是 NUL 结尾的 C 字符串） */
function rt_leak_write_name(p: int): void {
    var n = 0
    while n < 48 && Memory.load8(p, n) != 0 {
        n += 1
    }
    rt_write(-11, p, n)
}

/* 内置 kind → 类型名（与 RtKind 一致；用户类 flags=0 记为 Object） */
function rt_leak_kind_name(k: int): string {
    if k == 1 {
        return "String"
    }
    if k == 2 {
        return "Vector"
    }
    if k == 3 {
        return "Map"
    }
    if k == 4 {
        return "Set"
    }
    if k == 5 {
        return "Buffer"
    }
    if k == 7 {
        return "File"
    }
    if k == 8 {
        return "Error"
    }
    if k == 9 {
        return "Event"
    }
    if k == 10 {
        return "Array"
    }
    if k == 11 {
        return "Raw"
    }
    return "Object"
}

/* 泄漏报告：退出前调用（rt_mem_report 末尾） */
export function rt_leak_report(): void {
    if g_memleak == 0 || g_leak_cap == 0 {
        return
    }
    /* 先停止记账：报告自身的临时字符串不应计入泄漏 */
    g_memleak = 0
    var st = rt_plat_alloc(8 * 5)
    var clsCnt = rt_plat_alloc(8 * 13)
    var kindCnt = rt_plat_alloc(8 * 12)
    rt_leak_scan(st, clsCnt, kindCnt)
    var blocks = Memory.load(st, 0)
    var objs = Memory.load(st, 8)
    var bytes = Memory.load(st, 16)
    var big = Memory.load(st, 24)
    var stale = Memory.load(st, 32)
    if g_leak_base_st != 0 {
        blocks -= Memory.load(g_leak_base_st, 0)
        objs -= Memory.load(g_leak_base_st, 8)
        bytes -= Memory.load(g_leak_base_st, 16)
        big -= Memory.load(g_leak_base_st, 24)
    }
    if blocks < 0 {
        blocks = 0
    }
    if objs < 0 {
        objs = 0
    }
    if bytes < 0 {
        bytes = 0
    }
    if big < 0 {
        big = 0
    }
    print("yi: [leak] 运行期新增未释放 " + (string)blocks + " 个块，" + (string)bytes +
          " 字节（对象 " + (string)objs + " 个，超 64KiB 大块 " + (string)big +
          " 个；启动基线 " + (string)g_leak_base + " 个块）")
    if stale > 0 {
        print("yi: [leak] 跳过僵尸条目 " + (string)stale + " 条（已释放但未销账）")
    }
    if g_leak_dup > 0 || g_leak_miss > 0 {
        print("yi: [leak] 记账告警：重复登记 " + (string)g_leak_dup + " 次，释放未登记 " +
              (string)g_leak_miss + " 次")
    }
    if blocks == 0 {
        print("yi: [leak] 未检测到内存泄漏")
        return
    }
    var dist = ""
    var d2 = 0
    while d2 < 13 {
        var c = Memory.load(clsCnt, d2 * 8)
        if g_leak_base_cls != 0 {
            c -= Memory.load(g_leak_base_cls, d2 * 8)
        }
        if c > 0 {
            dist = dist + " " + (string)rt_class_size(d2) + "B×" + (string)c
        }
        d2 += 1
    }
    if dist.length > 0 {
        print("yi: [leak] 大小分布：" + dist)
    }
    var q = 0
    var shown = 0
    while q < 12 {
        var c2 = Memory.load(kindCnt, q * 8)
        if g_leak_base_kind != 0 {
            c2 -= Memory.load(g_leak_base_kind, q * 8)
        }
        if c2 > 0 {
            if shown == 0 {
                rt_write_out("yi: [leak] 类型分布：")
            } else {
                rt_write_out("，")
            }
            rt_write_out(rt_leak_kind_name(q))
            rt_write_out("×")
            rt_write_out(rt_string_from_i64(c2))
            shown += 1
        }
        q += 1
    }
    if shown > 0 {
        rt_write_out("\n")
    }
    /* 类分布：按类名（描述符 +32 的 C 字符串）统计前 12 种。
     * 只解引用 rt_new_object 登记过的描述符，绝不猜野指针。 */
    var names = rt_plat_alloc(8 * 12)
    var nums = rt_plat_alloc(8 * 12)
    var j = 0
    while j < 12 {
        Memory.store(names, j * 8, 0)
        Memory.store(nums, j * 8, 0)
        j += 1
    }
    var otherCls = 0
    var k3 = 0
    while k3 < g_leak_cap {
        var b3 = Memory.load(g_leak_tab, k3 * 8)
        if b3 != 0 && b3 != -1 && b3 >= g_heap_lo && b3 < g_heap_hi {
            if Memory.load(b3, 8) == RT_OBJ_MAGIC && Memory.load(b3, 0) >= 2 {
                var ds = Memory.load(b3 + 16, 0)
                if rt_desc_has(ds) {
                    var nm = Memory.load(ds, 32)
                    if nm != 0 {
                        var f3 = -1
                        var m3 = 0
                        while m3 < 12 {
                            if Memory.load(names, m3 * 8) == nm {
                                f3 = m3
                            }
                            m3 += 1
                        }
                        if f3 < 0 {
                            m3 = 0
                            while m3 < 12 {
                                if Memory.load(names, m3 * 8) == 0 && f3 < 0 {
                                    f3 = m3
                                }
                                m3 += 1
                            }
                            if f3 >= 0 {
                                Memory.store(names, f3 * 8, nm)
                                Memory.store(nums, f3 * 8, 0)
                            }
                        }
                        if f3 >= 0 {
                            Memory.store(nums, f3 * 8, Memory.load(nums, f3 * 8) + 1)
                        } else {
                            otherCls += 1
                        }
                    }
                }
            }
        }
        k3 += 1
    }
    var shown2 = 0
    j = 0
    while j < 12 {
        var np = Memory.load(names, j * 8)
        if np != 0 {
            if shown2 == 0 {
                rt_write_out("yi: [leak] 类分布：")
            } else {
                rt_write_out("，")
            }
            rt_leak_write_name(np)
            rt_write_out("×")
            rt_write_out(rt_string_from_i64(Memory.load(nums, j * 8)))
            shown2 += 1
        }
        j += 1
    }
    if shown2 > 0 {
        if otherCls > 0 {
            rt_write_out("，其它×")
            rt_write_out(rt_string_from_i64(otherCls))
        }
        rt_write_out("\n")
    }
    print("yi: [leak] 说明：以上是启动基线之外仍未释放的块（全局变量持有属正常）；")
    print("yi: [leak]       循环引用不会被引用计数回收，需用 weak 手动断开。")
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
