// ============================================================================
// YI 运行时 —— 内存泄漏检测（--memleak）
//
// 存活块登记表（开放寻址 + 墓碑）与退出时的泄漏报告：
//   rt_leak_enable()    打开跟踪（此后每次分配都登记）
//   rt_leak_snapshot()  记录快照（用于对比增量）
//   rt_leak_report()    扫描可达性并打印未释放的块
//
// 由 core.y 的 rt_alloc/rt_free 在 g_memleak 打开时调用。
// ============================================================================

import "os"

import "strconv"

export var g_memleak: int = 0

/* 打开泄漏跟踪：本文件的 g_memleak 是导出变量（其它包只读），
 * 编译器驱动的 --memleak 通过这个函数打开开关。 */
export function rt_enable_leak_tracking(): void {
    g_memleak = 1
}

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
        var v = *((Ptr<int>)((int)g_leak_tab + (slot * 8)))
        if v == base {
            g_leak_dup += 1
            return
        }
        if v == 0 {
            if hole >= 0 {
                *((Ptr<int>)((int)g_leak_tab + (hole * 8))) = base
                g_leak_tomb -= 1
            } else {
                *((Ptr<int>)((int)g_leak_tab + (slot * 8))) = base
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
        *((Ptr<int>)((int)g_leak_tab + (hole * 8))) = base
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
    var t = os.alloc(ncap * 8)
    if t == 0 {
        os.write_stdout("yi: out of memory (leak table)\n")
        os.exit(2)
    }
    memset(t, 0, ncap * 8)
    var old = g_leak_tab
    var ocap = g_leak_cap
    g_leak_tab = t
    g_leak_cap = ncap
    g_leak_num = 0
    g_leak_tomb = 0
    var i = 0
    while i < ocap {
        var v = *((Ptr<int>)((int)old + (i * 8)))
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
        var v = *((Ptr<int>)((int)g_leak_tab + (slot * 8)))
        if v == 0 {
            break
        }
        if v == base {
            *((Ptr<int>)((int)g_leak_tab + (slot * 8))) = -1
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
        *((Ptr<int>)((int)clsCnt + (i * 8))) = 0
        i += 1
    }
    i = 0
    while i < 12 {
        *((Ptr<int>)((int)kindCnt + (i * 8))) = 0
        i += 1
    }
    var blocks = 0
    var objs = 0
    var bytes = 0
    var big = 0
    var stale = 0
    var k = 0
    while k < g_leak_cap {
        var base = *((Ptr<int>)((int)g_leak_tab + (k * 8)))
        if base != 0 && base != -1 {
            if base < g_heap_lo || base >= g_heap_hi {
                stale += 1
            } else {
                var magic = *((Ptr<int>)((int)base + 8))
                if magic != RT_BLOCK_MAGIC && magic != RT_OBJ_MAGIC {
                    /* 僵尸条目：块已释放并被复用，不要再读块内内容 */
                    stale += 1
                } else {
                    blocks += 1
                    var cls = *((Ptr<int>)((int)base + 0))
                    if cls >= 0 && cls < 13 {
                        bytes += rt_class_size(cls)
                        *((Ptr<int>)((int)clsCnt + (cls * 8))) = *((Ptr<int>)((int)clsCnt + (cls * 8))) + 1
                    } else {
                        big += 1
                    }
                    if magic == RT_OBJ_MAGIC {
                        objs += 1
                        /* 16 字节载荷容不下对象头（flags 在 +16），
                         * 这类小块（Box/字节缓冲）统一记 Raw。 */
                        var kd = 11
                        if cls >= 2 {
                            kd = *((Ptr<int>)((int)(base + 32) + 0))
                            if kd < 0 || kd > 10 {
                                kd = 0
                            }
                        }
                        *((Ptr<int>)((int)kindCnt + (kd * 8))) = *((Ptr<int>)((int)kindCnt + (kd * 8))) + 1
                    }
                }
            }
        }
        k += 1
    }
    *((Ptr<int>)((int)st + 0)) = blocks
    *((Ptr<int>)((int)st + 8)) = objs
    *((Ptr<int>)((int)st + 16)) = bytes
    *((Ptr<int>)((int)st + 24)) = big
    *((Ptr<int>)((int)st + 32)) = stale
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
    var st = os.alloc(8 * 5)
    var clsCnt = os.alloc(8 * 13)
    var kindCnt = os.alloc(8 * 12)
    rt_leak_scan(st, clsCnt, kindCnt)
    g_leak_base = *((Ptr<int>)((int)st + 0))
    g_leak_base_st = st
    g_leak_base_cls = clsCnt
    g_leak_base_kind = kindCnt
}

/* -------------------------------------------------- 描述符登记表（--memleak 用）
 * 泄漏报告要打印"类名"，必须解引用对象 +0 的描述符。为了不去猜指针是否有效，
 * 这里把 rt_new_object 见过的描述符登记下来（只在 --memleak 时启用），
 * 报告里只解引用登记过的地址，避免野指针。 */
function rt_leak_write_name(p: int): void {
    var n = 0
    while n < 48 && *((Ptr<byte>)((int)p + n)) != 0 {
        n += 1
    }
    os.write(-11, p, n)
}

/* 内置 kind → 类型名：见 type.y 的 rt_kind_name */

/* 泄漏报告：退出前调用（rt_mem_report 末尾） */
export function rt_leak_report(): void {
    if g_memleak == 0 || g_leak_cap == 0 {
        return
    }
    /* 先停止记账：报告自身的临时字符串不应计入泄漏 */
    g_memleak = 0
    var st = os.alloc(8 * 5)
    var clsCnt = os.alloc(8 * 13)
    var kindCnt = os.alloc(8 * 12)
    rt_leak_scan(st, clsCnt, kindCnt)
    var blocks = *((Ptr<int>)((int)st + 0))
    var objs = *((Ptr<int>)((int)st + 8))
    var bytes = *((Ptr<int>)((int)st + 16))
    var big = *((Ptr<int>)((int)st + 24))
    var stale = *((Ptr<int>)((int)st + 32))
    if g_leak_base_st != 0 {
        blocks -= *((Ptr<int>)((int)g_leak_base_st + 0))
        objs -= *((Ptr<int>)((int)g_leak_base_st + 8))
        bytes -= *((Ptr<int>)((int)g_leak_base_st + 16))
        big -= *((Ptr<int>)((int)g_leak_base_st + 24))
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
        var c = *((Ptr<int>)((int)clsCnt + (d2 * 8)))
        if g_leak_base_cls != 0 {
            c -= *((Ptr<int>)((int)g_leak_base_cls + (d2 * 8)))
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
        var c2 = *((Ptr<int>)((int)kindCnt + (q * 8)))
        if g_leak_base_kind != 0 {
            c2 -= *((Ptr<int>)((int)g_leak_base_kind + (q * 8)))
        }
        if c2 > 0 {
            if shown == 0 {
                os.write_stdout("yi: [leak] 类型分布：")
            } else {
                os.write_stdout("，")
            }
            os.write_stdout(rt_kind_name(q))
            os.write_stdout("×")
            os.write_stdout(strconv.itoa(c2))
            shown += 1
        }
        q += 1
    }
    if shown > 0 {
        os.write_stdout("\n")
    }
    /* 类分布：按类名（描述符 +32 的 C 字符串）统计前 12 种。
     * 只解引用 rt_new_object 登记过的描述符，绝不猜野指针。 */
    var names = os.alloc(8 * 12)
    var nums = os.alloc(8 * 12)
    var j = 0
    while j < 12 {
        *((Ptr<int>)((int)names + (j * 8))) = 0
        *((Ptr<int>)((int)nums + (j * 8))) = 0
        j += 1
    }
    var otherCls = 0
    var k3 = 0
    while k3 < g_leak_cap {
        var b3 = *((Ptr<int>)((int)g_leak_tab + (k3 * 8)))
        if b3 != 0 && b3 != -1 && b3 >= g_heap_lo && b3 < g_heap_hi {
            if *((Ptr<int>)((int)b3 + 8)) == RT_OBJ_MAGIC && *((Ptr<int>)((int)b3 + 0)) >= 2 {
                var ds = *((Ptr<int>)((int)(b3 + 16) + 0))
                if rt_desc_has(ds) {
                    var nm = *((Ptr<int>)((int)ds + 32))
                    if nm != 0 {
                        var f3 = -1
                        var m3 = 0
                        while m3 < 12 {
                            if *((Ptr<int>)((int)names + (m3 * 8))) == nm {
                                f3 = m3
                            }
                            m3 += 1
                        }
                        if f3 < 0 {
                            m3 = 0
                            while m3 < 12 {
                                if *((Ptr<int>)((int)names + (m3 * 8))) == 0 && f3 < 0 {
                                    f3 = m3
                                }
                                m3 += 1
                            }
                            if f3 >= 0 {
                                *((Ptr<int>)((int)names + (f3 * 8))) = nm
                                *((Ptr<int>)((int)nums + (f3 * 8))) = 0
                            }
                        }
                        if f3 >= 0 {
                            *((Ptr<int>)((int)nums + (f3 * 8))) = *((Ptr<int>)((int)nums + (f3 * 8))) + 1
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
        var np = *((Ptr<int>)((int)names + (j * 8)))
        if np != 0 {
            if shown2 == 0 {
                os.write_stdout("yi: [leak] 类分布：")
            } else {
                os.write_stdout("，")
            }
            rt_leak_write_name(np)
            os.write_stdout("×")
            os.write_stdout(strconv.itoa(*((Ptr<int>)((int)nums + (j * 8)))))
            shown2 += 1
        }
        j += 1
    }
    if shown2 > 0 {
        if otherCls > 0 {
            os.write_stdout("，其它×")
            os.write_stdout(strconv.itoa(otherCls))
        }
        os.write_stdout("\n")
    }
    print("yi: [leak] 说明：以上是启动基线之外仍未释放的块（全局变量持有属正常）；")
    print("yi: [leak]       循环引用不会被引用计数回收，需用 weak 手动断开。")
}

/* -------------------------------------------------- 描述符登记表（--memleak 用）
 * 泄漏报告要打印"类名"，必须解引用对象 +0 的描述符。为了不去猜指针是否有效，
 * 这里把 rt_new_object 见过的描述符登记下来（只在 --memleak 时启用），
 * 报告里只解引用登记过的地址，避免野指针。
 * 表本身用平台内存分配，不经过 rt_alloc，避免递归记账。 */
var g_desc_tab: int = 0
var g_desc_cap: int = 0
var g_desc_num: int = 0

function rt_desc_grow(): void {
    var ncap = 256
    if g_desc_cap > 0 {
        ncap = g_desc_cap * 2
    }
    var t = os.alloc(ncap * 8)
    if t == 0 {
        return
    }
    memset(t, 0, ncap * 8)
    var old = g_desc_tab
    var ocap = g_desc_cap
    g_desc_tab = t
    g_desc_cap = ncap
    g_desc_num = 0
    var i = 0
    while i < ocap {
        var d = *((Ptr<int>)((int)old + (i * 8)))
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
        var v = *((Ptr<int>)((int)g_desc_tab + (slot * 8)))
        if v == 0 {
            *((Ptr<int>)((int)g_desc_tab + (slot * 8))) = d
            g_desc_num += 1
            return
        }
        if v == d {
            return
        }
        i += 1
    }
}

export function rt_desc_has(d: int): bool {
    if d == 0 || g_desc_cap == 0 {
        return false
    }
    var mask = g_desc_cap - 1
    var h = ((d >> 4) * 2654435761) & mask
    var i = 0
    while i < g_desc_cap {
        var v = *((Ptr<int>)((int)g_desc_tab + (((h + i) & mask) * 8)))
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
