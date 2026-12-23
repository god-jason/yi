// ============================================================================
// YI 运行时（YI 语言实现）—— 对象基类 Object 与对象分配
//
// 所有类（String / Vector / Map / Buffer / Error 以及用户类）在类本身没有
// 显式父类时，由编译器隐式继承 Object。Object 不带字段，只提供默认方法，
// 因此不会改变任何类的对象布局：
//   toString()  字符串表示（默认类型名，子类可覆盖）
//   typeName()  类型名（取类型描述符里的名字）
//   equals()    相等判定（默认引用相等，子类可覆盖）
//
// 运行时对象头的 [16] 是父类型描述符指针，"x is Object" 对任何类实例为真。
//
// rt_new_object(desc) 按类型描述符里的 size 分配并清零字段，是 new 的落点；
// rt_is_obj 判定指针是否为本分配器给出的对象块起点（ARC 的 retain/release 用）。
// ============================================================================



export class Object {
    /* 类型名（类型描述符里的名字；无描述符返回空串） */
    typeName(): string {
        var tn = rt_type_name(this)
        if tn == 0 {
            return ""
        }
        return String.fromCString(tn)
    }

    /* 默认字符串表示：类型名 */
    toString(): string {
        return this.typeName()
    }

    /* 默认相等：引用相等（子类可覆盖） */
    equals(other: Object): bool {
        return this == other
    }
}

/* ---------------------------------------------------------------- 对象分配 */

export function rt_new_object(desc: int): int {
    var sz = 32
    if desc != 0 {
        sz = *((Ptr<int>)((int)desc + 24))
    }
    if sz < 24 {
        sz = 32
    }
    var p = rt_alloc(sz)
    *((Ptr<int>)((int)p + 0)) = desc
    *((Ptr<int>)((int)p + 8)) = 1
    *((Ptr<int>)((int)p + 16)) = 0
    /* 字段清零：块可能来自空闲链表（里面有上一个对象的残值），
     * 字段赋值会"释放旧值"，残值被当成对象指针释放就会误杀别的对象。 */
    if sz > 24 {
        memset(p + 24, 0, sz - 24)
    }
    /* 标记为"对象块"：rt_retain/rt_release 只认这个标记 */
    *((Ptr<int>)((int)(p - 16) + 8)) = RT_OBJ_MAGIC
    /* --memleak：登记描述符，泄漏报告据此安全打印类名 */
    if g_memleak != 0 && desc != 0 {
        rt_desc_add(desc)
    }
    return p
}

/* 编译器内联对象统一走此分配器：rt_alloc 后写对象头——块标记改写成
 * RT_OBJ_MAGIC（rt_is_obj 据此认可）、rc=1（此后归 ARC 管）、flags=kind
 * （rt_destroy 据此分派释放 data 缓冲与元素）。kind=0 表示普通对象/字符串
 * 或原生数组（只按整块回收），kind!=0 表示 Vector/Map 等容器。
 * 注意：closure 这类"裸块"不走这里（它的 +8 是外层帧指针），直接用 rt_alloc。 */
export function rt_obj_alloc(n: int, kind: int): int {
    var p = rt_alloc(n)
    *((Ptr<int>)((int)p + 8)) = 1
    *((Ptr<int>)((int)p + 16)) = kind
    /* 块标记改成对象标记：rt_retain/rt_release 只认这个标记 */
    *((Ptr<int>)((int)(p - 16) + 8)) = RT_OBJ_MAGIC
    return p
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
    return *((Ptr<int>)((int)base + 8)) == RT_OBJ_MAGIC
}
