// ============================================================================
// YI 运行时 —— 引用计数回收（ARC）
//
// 对象头 24 字节：[0]类型描述符 [8]引用计数 rc [16]flags（内置 kind 标记），
// 字段从 +24 开始。rc <= 0 视为静态/常量对象，不参与计数。
//
//   rt_retain / rt_release   计数增减；归零后交给 rt_destroy
//   rt_destroy               按对象头 flags 回收 data 缓冲与容器元素
//   class Arc                beginTeardown() 打开归零即回收；destroyed() 统计
//
// 逐点回收默认关闭（见 core.y 的 rt_init 说明）：只计数不归还，进程退出时由
// 操作系统回收；需要真正归还内存时调用 Arc.beginTeardown()。
// ============================================================================

/* 归零后是否真正回收（1 = 回收）：由 rt_init 赋值，见 core.y 的说明 */
export var g_arc_free: int = 0

/* 引用计数保留：rc++（rc <= 0 视为静态/常量对象，不计数） */
export function rt_retain(o: int): void {
    if !rt_is_obj(o) {
        return
    }
    var rc = rt_mem_load(o, 8)
    if rc <= 0 {
        return
    }
    rt_mem_store(o, 8, rc + 1)
}

/* 引用计数释放：rc--；归零后交给 rt_destroy 回收 */
export function rt_release(o: int): void {
    if o == 0 {
        return
    }
    if !rt_is_obj(o) {
        g_arc_bare += 1
        if g_arc_dbg != 0 {
            rt_write_out("arc: non-object release\n")
        }
        return
    }
    var rc = rt_mem_load(o, 8)
    if rc <= 0 {
        /* 已经归零还来 release：说明前面有地方多减了一次 */
        g_arc_over += 1
        if g_arc_dbg != 0 {
            rt_write_out("arc: over-release\n")
        }
        return
    }
    rc -= 1
    rt_mem_store(o, 8, rc)
    if rc > 0 {
        return
    }
    if g_arc_dbg != 0 {
        rt_write_out("arc: rc0\n")
    }
    if g_arc_free != 0 {
        rt_destroy(o)
    }
}

/* 指针是否是本分配器给出的"对象块起点"。
 * 装箱值、数据缓冲、内部指针的块标记不是 RT_OBJ_MAGIC，一律拒绝，
 * 这样 ARC 的漏 retain / 多 release 只会造成泄漏，不会踩坏内存。 */
function rt_is_obj(o: int): bool {
    if o == 0 {
        return false
    }
    var base = o - 16
    if base < g_heap_lo || base >= g_heap_hi {
        return false
    }
    return rt_mem_load(base, 8) == RT_OBJ_MAGIC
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

/* ARC 控制入口（类静态方法：编译器源码可以直接调用，普通运行时函数
 * 不在编译器文件的可见范围内）。 */
export class Arc {
    /* 进入"整体拆解"阶段：此后 release 归零就真正回收对象块、data 缓冲与
     * 容器元素。此时不会再有借用，可以安全回收。 */
    static function beginTeardown(): void {
        g_arc_free = 1
    }

    /* 归零销毁次数（--memleak 报告里展示） */
    static function destroyed(): int {
        return g_arc_destroy
    }
}

/* 归零销毁：按对象头 flags（+16）里的内置 kind 归还 data 缓冲与元素。
 * 这个标记由创建方写入（codegen 建容器/原生数组时写，运行时分配字符串时写）；
 * 用户类保持 0，此时只回收对象块本身 —— 不会把普通字段当成容器字段去释放。
 * 注意不能用 +24 的 kind 字段判断：用户类（如编译器的 CoffSym kind=4）
 * 也可能有同名同值的第一个字段，会被误判成容器。 */
function rt_destroy(o: int): void {
    g_arc_destroy += 1
    var kind = rt_mem_load(o, RtOff.Flags)
    var d = 0
    if kind != 0 {
        d = rt_mem_load(o, RtOff.Data)
        if d != 0 && (d < g_heap_lo || d >= g_heap_hi) {
            /* 缓冲指针不在堆内（已损坏/非本分配器）：只回收对象块本身 */
            d = 0
        }
    }
    if kind == RtKind.String {
        /* 数字格式化把 data 指针前移过：aux 保存原始块起点 */
        var orig = rt_mem_load(o, RtOff.Aux)
        if orig != 0 {
            d = orig
        }
    } else if kind == RtKind.Vector {
        var nv = rt_mem_load(o, RtOff.Len)
        if nv > 0 && nv <= 1048576 && d != 0 {
            rt_coll_release_range(d, nv)
        }
    } else if kind == RtKind.Map {
        var nm = rt_mem_load(o, RtOff.Cap)
        if nm < 0 || nm > 1048576 || d == 0 {
            nm = 0
        }
        var i = 0
        while i < nm {
            var e = d + i * 32
            if rt_mem_load(e, 0) != -1 {
                rt_coll_release_box(e)
                rt_coll_release_box(e + 16)
            }
            i += 1
        }
    } else if kind == RtKind.Set {
        var ns = rt_mem_load(o, RtOff.Cap)
        if ns < 0 || ns > 1048576 || d == 0 {
            ns = 0
        }
        var j = 0
        while j < ns {
            var e2 = d + j * 32
            if rt_mem_load(e2, 0) != -1 {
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
    rt_mem_store(o, 8, 0)
    rt_free(o)
}
