// ============================================================================
// YI 运行时 —— 引用计数回收（ARC）
//
// 对象头 24 字节：[0]类型描述符 [8]引用计数 rc [16]flags（内置 kind 标记），
// 字段从 +24 开始。rc <= 0 视为静态/常量对象，不参与计数。
//
//   rt_retain / rt_release   计数增减；归零后交给 rt_destroy
//   rt_destroy               按对象头 flags 回收 data 缓冲与容器元素
//
// 逐点回收默认**开启**（rt_init 置 g_arc_free = 1）：归零即归还 data 缓冲、
// 容器元素与对象块；环境变量 YI_ARC=0 关闭（只计数不回收，直到进程结束）。
// ============================================================================

import "reflect"

/* 归零后是否真正回收（1 = 回收）：由 rt_init 赋值，见 core.y 的说明 */
export var g_arc_free: int = 0

/* 引用计数保留：rc++（rc <= 0 视为静态/常量对象，不计数） */
export function rt_retain(o: int): void {
    if !rt_is_obj(o) {
        return
    }
    var rc = *((Ptr<int>)((int)o + 8))
    if rc <= 0 {
        return
    }
    *((Ptr<int>)((int)o + 8)) = rc + 1
}

/* 引用计数释放：rc--；归零后交给 rt_destroy 回收 */
export function rt_release(o: int): void {
    if o == 0 {
        return
    }
    if !rt_is_obj(o) {
        g_arc_bare += 1
        if g_arc_dbg != 0 {
            os.write_stdout("arc: non-object release\n")
        }
        return
    }
    var rc = *((Ptr<int>)((int)o + 8))
    if rc <= 0 {
        /* 已经归零还来 release：说明前面有地方多减了一次 */
        g_arc_over += 1
        if g_arc_dbg != 0 {
            os.write_stdout("arc: over-release\n")
        }
        return
    }
    rc -= 1
    *((Ptr<int>)((int)o + 8)) = rc
    if rc > 0 {
        return
    }
    if g_arc_dbg != 0 {
        os.write_stdout("arc: rc0\n")
    }
    if g_arc_free != 0 {
        rt_destroy(o)
    }
}

/* 回收统计（--leak-check 观察用）：归零销毁次数 / 调用字段助手次数 */
export var g_arc_destroy: int = 0
export var g_arc_fields: int = 0
/* ARC 自检统计：过度释放（计数已归零还 release）与非对象释放的次数。
 * 归零销毁如果踩到"还有人引用"的对象，通常先在这里留下痕迹。 */
export var g_arc_over: int = 0
export var g_arc_bare: int = 0
/* ARC 自检输出开关（0 关，非 0 打印 over-release / non-object / rc0 诊断） */
export var g_arc_dbg: int = 0
/* 隔离模式（YI_ARC=quar / quar2）：回收时把块填成 0xDD 且不放回空闲链表，
 * 用后释放会稳定读到垃圾值；quar2 额外保留对象块本身（判断悬垂引用是对象还是缓冲）。 */
export var g_arc_quar: int = 0

/* 归零销毁：按对象头 flags（+16）里的内置 kind 归还 data 缓冲与元素。
 * 这个标记由创建方写入（codegen 建容器/原生数组时写，运行时分配字符串时写）；
 * 用户类保持 0，此时只回收对象块本身 —— 不会把普通字段当成容器字段去释放。
 * 注意不能用 +24 的 kind 字段判断：用户类（如编译器的 CoffSym kind=4）
 * 也可能有同名同值的第一个字段，会被误判成容器。 */
function rt_destroy(o: int): void {
    g_arc_destroy += 1
    var kind = *((Ptr<int>)((int)o + reflect.Off.Flags))
    var d = 0
    if kind != 0 {
        d = *((Ptr<int>)((int)o + reflect.Off.Data))
        if d != 0 && (d < g_heap_lo || d >= g_heap_hi) {
            /* 缓冲指针不在堆内（已损坏/非本分配器）：只回收对象块本身 */
            d = 0
        }
    }
    if kind == reflect.Kind.String {
        /* 数字格式化把 data 指针前移过：aux 保存原始块起点 */
        var orig = *((Ptr<int>)((int)o + reflect.Off.Aux))
        if orig != 0 {
            d = orig
        }
    } else if kind == reflect.Kind.Vector {
        var nv = *((Ptr<int>)((int)o + reflect.Off.Len))
        if nv > 0 && nv <= 1048576 && d != 0 {
            rt_coll_release_range(d, nv)
        }
    } else if kind == reflect.Kind.Map {
        var nm = *((Ptr<int>)((int)o + reflect.Off.Cap))
        if nm < 0 || nm > 1048576 || d == 0 {
            nm = 0
        }
        var i = 0
        while i < nm {
            var e = d + i * 32
            if *((Ptr<int>)((int)e + 0)) != -1 {
                rt_coll_release_box(e)
                rt_coll_release_box(e + 16)
            }
            i += 1
        }
    } else if kind == reflect.Kind.Set {
        var ns = *((Ptr<int>)((int)o + reflect.Off.Cap))
        if ns < 0 || ns > 1048576 || d == 0 {
            ns = 0
        }
        var j = 0
        while j < ns {
            var e2 = d + j * 32
            if *((Ptr<int>)((int)e2 + 0)) != -1 {
                rt_coll_release_box(e2)
            }
            j += 1
        }
    }
    /* 原生数组（Array）：元素所有权没有逐点记账（字面量填充不 retain），
     * 只归还 data 缓冲，元素留给上层显式释放，避免误杀仍在使用的对象。 */
    if d != 0 {
        rt_free(d)
    }
    *((Ptr<int>)((int)o + 8)) = 0
    if g_arc_quar == 2 {
        /* 诊断模式 quar2：只回收缓冲，不回收对象块（判断悬垂引用是对象还是缓冲） */
        return
    }
    rt_free(o)
}
