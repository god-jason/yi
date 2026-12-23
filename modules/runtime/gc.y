// ============================================================================
// YI 运行时 —— 引用计数回收（ARC）
//
// 对象头 24 字节：[0]类型描述符 [8]引用计数 rc [16]flags（内置 kind 标记），
// 字段从 +24 开始。rc <= 0 视为静态/常量对象，不参与计数。
//
//   rt_retain / rt_release   计数增减；归零后交给 rt_destroy
//   rt_destroy               按对象头 flags 回收 data 缓冲与容器元素
//
// 逐点回收**始终开启**：引用计数归零即归还 data 缓冲、容器元素与对象块
// （不提供关闭开关；内存用完就释放）。
// ============================================================================



/* 打开字段回收开关。由编译器（YI 自身生成的二进制）在 main 入口调用：
 * 描述符带 +72 字段回收表时才能安全启用，否则会按错误的偏移去释放字段。 */
export function rt_enable_field_release(): void {
    if g_field_rel_on < 0 {
        /* 该产物没有字段回收表（见 rt_disable_field_release），保持关闭 */
        return
    }
    g_field_rel_on = 1
}

/* 关闭字段回收：y2 生成的二进制里对象头 [0] 是类 id 哈希而不是类型描述符指针，
 * 读 +72 的字段回收表会解引用一个非法地址。所以 y2 的入口桩在 main 之前调它，
 * 把开关钉成"永不打开"（-1），main 里的 rt_enable_field_release 会直接返回。 */
export function rt_disable_field_release(): void {
    g_field_rel_on = -1
}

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
        return
    }
    var rc = *((Ptr<int>)((int)o + 8))
    if rc <= 0 {
        /* 已经归零还来 release：说明前面有地方多减了一次 */
        g_arc_over += 1
        return
    }
    rc -= 1
    *((Ptr<int>)((int)o + 8)) = rc
    if rc > 0 {
        return
    }
    rt_destroy(o)
}

/* 回收统计（--leak-check 观察用）：归零销毁次数 / 调用字段助手次数 */
export var g_arc_destroy: int = 0
export var g_arc_fields: int = 0
/* ARC 自检统计：过度释放（计数已归零还 release）与非对象释放的次数。
 * 归零销毁如果踩到"还有人引用"的对象，通常先在这里留下痕迹。 */
export var g_arc_over: int = 0
export var g_arc_bare: int = 0
/* 字段回收开关：由编译器在 main 入口置 1。stage-0（C 实现）生成的二进制
 * 没有该语句，且它写出的描述符只有 7 个字，读 +72 会越界，
 * 因此必须用开关隔离，只对 YI 自己生成的二进制启用。 */
export var g_field_rel_on: int = 0
/* 归零销毁：按对象头 flags（+16）里的内置 kind 归还 data 缓冲与元素。
 * 这个标记由创建方写入（codegen 建容器/原生数组时写，运行时分配字符串时写）；
 * 用户类保持 0，此时只回收对象块本身 —— 不会把普通字段当成容器字段去释放。
 * 注意不能用 +24 的 kind 字段判断：用户类（如编译器的 CoffSym kind=4）
 * 也可能有同名同值的第一个字段，会被误判成容器。 */
function rt_destroy(o: int): void {
    g_arc_destroy += 1
    var kind = *((Ptr<int>)((int)o + Off.Flags))
    var d = 0
    if kind != 0 {
        d = *((Ptr<int>)((int)o + Off.Data))
        if d != 0 && (d < g_heap_lo || d >= g_heap_hi) {
            /* 缓冲指针不在堆内（已损坏/非本分配器）：只回收对象块本身 */
            d = 0
        }
    }
    if kind == Kind.String {
        /* 数字格式化把 data 指针前移过：aux 保存原始块起点 */
        var orig = *((Ptr<int>)((int)o + Off.Aux))
        if orig != 0 {
            d = orig
        }
    } else if kind == Kind.Vector {
        var nv = *((Ptr<int>)((int)o + Off.Len))
        /* 元素宽度/标签：紧凑存放时按 esz 逐个 release，整箱（16）走老路径。
         * 宽度不在 1/2/4/8/16 之内说明不是本运行时的容器（防御性按整箱处理）。 */
        var ev = *((Ptr<int>)((int)o + Off.ESz))
        var tv = *((Ptr<int>)((int)o + Off.ETag))
        if ev != 1 && ev != 2 && ev != 4 && ev != 8 && ev != 16 {
            ev = 16
        }
        if nv > 0 && nv <= 1048576 && d != 0 {
            rt_coll_release_range_esz(d, nv, ev, tv)
        }
    } else if kind == Kind.Map {
        var nm = *((Ptr<int>)((int)o + Off.Cap))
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
    } else if kind == Kind.Set {
        var ns = *((Ptr<int>)((int)o + Off.Cap))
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
    /* 用户类对象（flags=0）：按描述符 +72 的字段回收表释放持有引用的字段。
     * 表由编译器生成，只含 isArcTy 的字段（泛型擦除字段已排除），
     * 与字段赋值的 retain 配平。 */
    if kind == 0 && g_field_rel_on > 0 {
        var desc = *((Ptr<int>)((int)o + 0))
        if desc != 0 {
            var tab = *((Ptr<int>)((int)desc + 72))
            if tab != 0 {
                var nf = *((Ptr<int>)((int)tab + 0))
                if nf > 0 && nf < 1024 {
                    g_arc_fields += nf
                    var fi = 0
                    while fi < nf {
                        var fo = *((Ptr<int>)((int)tab + 8 + fi * 8))
                        rt_release(*((Ptr<int>)((int)o + fo)))
                        fi += 1
                    }
                }
            }
        }
    }
    /* 原生数组（Array）：元素所有权没有逐点记账（字面量填充不 retain），
     * 只归还 data 缓冲，元素留给上层显式释放，避免误杀仍在使用的对象。 */
    if d != 0 {
        rt_free(d)
    }
    *((Ptr<int>)((int)o + 8)) = 0
    rt_free(o)
}
