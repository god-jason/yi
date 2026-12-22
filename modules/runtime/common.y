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
    if ta == reflect.Tag.Ref && va != 0 && vb != 0 &&
       *((Ptr<int>)((int)va + reflect.Off.Kind)) == reflect.Kind.String &&
       *((Ptr<int>)((int)vb + reflect.Off.Kind)) == reflect.Kind.String {
        var sa = rt_mem_as_string(va)
        var sb = rt_mem_as_string(vb)
        return sa.equals(sb)
    }
    return false
}

/* 字符串对象 → FNV-1a（按 UTF-8 字节） */
export function rt_coll_hash_str(s: int): int {
    var n = *((Ptr<int>)((int)s + reflect.Off.Len))
    var d = *((Ptr<int>)((int)s + reflect.Off.Data))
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
    if t == reflect.Tag.Nil {
        return 0
    }
    if t == reflect.Tag.Ref {
        if v != 0 && *((Ptr<int>)((int)v + reflect.Off.Kind)) == reflect.Kind.String {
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
    if *((Ptr<int>)((int)b + 0)) == reflect.Tag.Ref {
        rt_retain(*((Ptr<int>)((int)b + 8)))
    }
}

export function rt_coll_release_box(b: int): void {
    if b == 0 {
        return
    }
    if *((Ptr<int>)((int)b + 0)) == reflect.Tag.Ref {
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

/* ---------------------------------------------------- 裸装箱复制（16 字节）
 * 容器内部的元素槽是裸指针，直接按两字复制，不经过 Any 方法调用。 */
export function coll_box_copy(dst: int, src: int): void {
    *((Ptr<int>)((int)dst + 0)) = *((Ptr<int>)((int)src + 0))
    *((Ptr<int>)((int)dst + 8)) = *((Ptr<int>)((int)src + 8))
}
