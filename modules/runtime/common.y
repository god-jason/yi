// ============================================================================
// YI 基础库（runtime）—— 容器公共逻辑（Vector / List / Map / Set 共用）
//
// 容器已并入 runtime：编译任何程序都会自动并入，不需要 import。
//
// 这四个容器的元素/键在运行期都是 16 字节装箱值（{tag, payload}），
// "相等"与"哈希"规则必须完全一致，否则同一个键在不同容器里会落到不同槽位。
// 因此这里集中一份实现，各容器方法退化为一行转发。
//
//   rt_coll_same_box  装箱值相等（字符串按内容比较）
//   rt_coll_hash_str  字符串对象 → FNV-1a 哈希
//   rt_coll_hash_box  装箱值 → 哈希
// ============================================================================

/* 装箱值相等：tag 必须相同；引用值先比地址，字符串再按内容比 */
export function rt_coll_same_box(a: int, b: int): bool {
    var ta = *((Ptr<int>)((int)a + 0))
    var tb = *((Ptr<int>)((int)b + 0))
    if ta != tb {
        return false
    }
    var va = *((Ptr<int>)((int)a + 8))
    var vb = *((Ptr<int>)((int)b + 8))
    if va == vb {
        return true
    }
    if ta == Tag.Ref && va != 0 && vb != 0 &&
       *((Ptr<int>)((int)va + Off.Kind)) == Kind.String &&
       *((Ptr<int>)((int)vb + Off.Kind)) == Kind.String {
        var sa = rt_mem_as_string(va)
        var sb = rt_mem_as_string(vb)
        return sa.equals(sb)
    }
    return false
}

/* 字符串对象 → FNV-1a（按 UTF-8 字节） */
export function rt_coll_hash_str(s: int): int {
    var n = *((Ptr<int>)((int)s + Off.Len))
    var d = *((Ptr<int>)((int)s + Off.Data))
    var h = 2166136261
    var i = 0
    while i < n {
        h = (h * 16777619) + *((Ptr<byte>)((int)d + i))
        i += 1
    }
    return h
}

/* 装箱值 → 哈希：nil 为 0，字符串按内容，其余按载荷混合 */
export function rt_coll_hash_box(b: int): int {
    var t = *((Ptr<int>)((int)b + 0))
    var v = *((Ptr<int>)((int)b + 8))
    if t == Tag.Nil {
        return 0
    }
    if t == Tag.Ref {
        if v != 0 && *((Ptr<int>)((int)v + Off.Kind)) == Kind.String {
            return rt_coll_hash_str(v)
        }
        return v
    }
    return v * 31
}

/* ---------------------------------------------------- 容器持有元素（ARC）
 * 容器是元素的所有者：写入时对引用载荷 retain，删除/销毁时 release。
 * 只有 tag = Ref 的载荷才是对象指针，整数/浮点等原始值不需要计数。 */

export function rt_coll_retain_box(b: int): void {
    if b == 0 {
        return
    }
    if *((Ptr<int>)((int)b + 0)) == Tag.Ref {
        rt_retain(*((Ptr<int>)((int)b + 8)))
    }
}

export function rt_coll_release_box(b: int): void {
    if b == 0 {
        return
    }
    if *((Ptr<int>)((int)b + 0)) == Tag.Ref {
        rt_release(*((Ptr<int>)((int)b + 8)))
    }
}

/* 一段连续装箱值（16 字节步长）的批量 release，销毁容器时用 */
export function rt_coll_release_range(base: int, n: int): void {
    var i = 0
    while i < n {
        rt_coll_release_box(base + i * 16)
        i += 1
    }
}

/* 一段连续元素的批量 release：元素按 esz 宽度紧凑存放（esz == 16 为整箱）。
 * 只有引用元素（tag = Ref）才需要减计数。销毁 Vector 时用。 */
export function rt_coll_release_range_esz(base: int, n: int, esz: int, tag: int): void {
    if esz == 16 {
        rt_coll_release_range(base, n)
        return
    }
    if tag != Tag.Ref {
        return
    }
    var i = 0
    while i < n {
        rt_release(*((Ptr<int>)((int)base + i * esz)))
        i += 1
    }
}

/* ---------------------------------------------------- 紧凑元素 ↔ 装箱值
 * 容器的元素按自然宽度紧凑存放（1/2/4/8 字节），esz == 16 表示整箱存放。
 * 装箱值（16 字节箱）是所有泛型接口的交换格式，宽度/标签的分派只写这一份：
 *   rt_coll_elem_load   紧凑元素 → 载荷值（扩展到 64 位槽）
 *   rt_coll_elem_store  载荷值 → 紧凑元素
 *   rt_coll_elem_box    紧凑元素 → 16 字节箱
 *   rt_coll_box_elem    16 字节箱 → 紧凑元素
 * float32 元素在槽里是双精度位模式，收窄/展开走 f64_to_f32 / f32_to_f64。 */

/* 位模式 → 浮点值（按存储重新解释） */
function rt_bits_f64(b: int): float {
    var v = b
    var p: Ptr<float> = (Ptr<float>)&v
    return *p
}

export function rt_coll_elem_load(e: int, esz: int, tag: int): int {
    if esz == 8 {
        return *((Ptr<int>)((int)e + 0))
    }
    if esz == 4 {
        if tag == Tag.Float {
            return rt_mem_f64_bits(f32_to_f64(*((Ptr<uint32>)((int)e + 0))))
        }
        if tag == Tag.Int {
            return *((Ptr<int32>)((int)e + 0))
        }
        return *((Ptr<uint32>)((int)e + 0))
    }
    if esz == 2 {
        if tag == Tag.Int {
            return *((Ptr<int16>)((int)e + 0))
        }
        return *((Ptr<uint16>)((int)e + 0))
    }
    return *((Ptr<byte>)((int)e + 0))
}

export function rt_coll_elem_store(e: int, v: int, esz: int, tag: int): void {
    if esz == 8 {
        *((Ptr<int>)((int)e + 0)) = v
        return
    }
    if esz == 4 {
        if tag == Tag.Float {
            *((Ptr<uint32>)((int)e + 0)) = f64_to_f32(rt_bits_f64(v))
            return
        }
        *((Ptr<uint32>)((int)e + 0)) = v & 4294967295
        return
    }
    if esz == 2 {
        *((Ptr<uint16>)((int)e + 0)) = v & 65535
        return
    }
    *((Ptr<byte>)((int)e + 0)) = v & 255
}

export function rt_coll_elem_box(box: int, e: int, esz: int, tag: int): void {
    *((Ptr<int>)((int)box + 0)) = tag
    *((Ptr<int>)((int)box + 8)) = rt_coll_elem_load(e, esz, tag)
}

export function rt_coll_box_elem(box: int, e: int, esz: int, tag: int): void {
    rt_coll_elem_store(e, *((Ptr<int>)((int)box + 8)), esz, tag)
}

/* ---------------------------------------------------- 裸装箱复制（16 字节）
 * 容器内部的元素槽是裸指针，直接按两字复制，不经过 Any 方法调用。 */
export function coll_box_copy(dst: int, src: int): void {
    *((Ptr<int>)((int)dst + 0)) = *((Ptr<int>)((int)src + 0))
    *((Ptr<int>)((int)dst + 8)) = *((Ptr<int>)((int)src + 8))
}
