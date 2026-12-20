// ============================================================================
// YI 运行时（YI 语言实现）—— 对象模型与反射
//
// 对象分配、接口表查找、is 判定、错误类型描述符，以及 @meta 元数据读取。
// 类型描述符：type/kind/parent/ifaceId/size/itab/meta...
// ============================================================================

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
    /* 字段清零：块可能来自空闲链表（里面有上一个对象的残值），
     * 字段赋值会"释放旧值"，残值被当成对象指针释放就会误杀别的对象。 */
    if sz > 24 {
        rt_memset(p + 24, 0, sz - 24)
    }
    /* 标记为"对象块"：rt_retain/rt_release 只认这个标记 */
    Memory.store(p - 16, 8, RT_OBJ_MAGIC)
    /* --memleak：登记描述符，泄漏报告据此安全打印类名 */
    if g_memleak != 0 && desc != 0 {
        rt_desc_add(desc)
    }
    return p
}

/* 引用计数保留：rc++（rc <= 0 视为静态/常量对象，不计数） */
export function rt_retain(o: int): void {
    if !rt_is_obj(o) {
        return
    }
    var rc = Memory.load(o, 8)
    if rc <= 0 {
        return
    }
    Memory.store(o, 8, rc + 1)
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
    var rc = Memory.load(o, 8)
    if g_arc_dbg == 2 && g_arc_dbg_n < 24 {
        g_arc_dbg_n += 1
        rt_write_out("arc rc=" + rt_string_from_i64(rc) +
                     " kind=" + rt_string_from_i64(Memory.load(o, 16)) + "\n")
    }
    if rc <= 0 {
        /* 已经归零还来 release：说明前面有地方多减了一次 */
        g_arc_over += 1
        if g_arc_dbg != 0 {
            rt_write_out("arc: over-release\n")
        }
        return
    }
    rc -= 1
    Memory.store(o, 8, rc)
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
    return Memory.load(base, 8) == RT_OBJ_MAGIC
}

/* 回收统计（--leak-check 观察用）：归零销毁次数 / 调用字段助手次数 */
export var g_arc_destroy: int = 0
export var g_arc_fields: int = 0
/* ARC 自检统计：过度释放（计数已归零还 release）与非对象释放的次数。
 * 归零销毁如果踩到"还有人引用"的对象，通常先在这里留下痕迹。 */
export var g_arc_over: int = 0
export var g_arc_bare: int = 0
/* ARC 自检输出开关（0 关，2 打印每次 release 的计数） */
export var g_arc_dbg: int = 0
var g_arc_dbg_n: int = 0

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
    var kind = Memory.load(o, RtOff.Flags)
    var d = 0
    if kind != 0 {
        d = Memory.load(o, RtOff.Data)
        if d != 0 && (d < g_heap_lo || d >= g_heap_hi) {
            /* 缓冲指针不在堆内（已损坏/非本分配器）：只回收对象块本身 */
            d = 0
        }
    }
    if kind == RtKind.String {
        /* 数字格式化把 data 指针前移过：aux 保存原始块起点 */
        var orig = Memory.load(o, RtOff.Aux)
        if orig != 0 {
            d = orig
        }
    } else if kind == RtKind.Vector {
        var nv = Memory.load(o, RtOff.Len)
        if nv > 0 && nv <= 1048576 && d != 0 {
            rt_coll_releaseRange(d, nv)
        }
    } else if kind == RtKind.Map {
        var nm = Memory.load(o, RtOff.Cap)
        if nm < 0 || nm > 1048576 || d == 0 {
            nm = 0
        }
        var i = 0
        while i < nm {
            var e = d + i * 32
            if Memory.load(e, 0) != -1 {
                rt_coll_releaseBox(e)
                rt_coll_releaseBox(e + 16)
            }
            i += 1
        }
    } else if kind == RtKind.Set {
        var ns = Memory.load(o, RtOff.Cap)
        if ns < 0 || ns > 1048576 || d == 0 {
            ns = 0
        }
        var j = 0
        while j < ns {
            var e2 = d + j * 32
            if Memory.load(e2, 0) != -1 {
                rt_coll_releaseBox(e2)
            }
            j += 1
        }
    }
    /* 原生数组（Array）：元素所有权没有逐点记账（字面量填充不 retain），
     * 只归还 data 缓冲，元素留给上层显式释放，避免误杀仍在使用的对象。 */
    if d != 0 {
        rt_free(d)
    }
    Memory.store(o, 8, 0)
    rt_free(o)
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
    /* 反射写入是"裸 8 字节"写入：v 可能是引用（字符串/对象），
     * 字段持有它就要计数 +1；非指针值会被 rt_retain 的校验直接忽略。 */
    rt_retain(v)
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

