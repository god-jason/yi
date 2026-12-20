// ============================================================================
// YI 运行时 —— 集合类公共逻辑（Vector / List / Map / Set 共用）
//
// 这四个容器的元素/键在运行期都是 16 字节装箱值（{tag, payload}），
// "相等"与"哈希"规则必须完全一致，否则同一个键在不同容器里会落到不同槽位。
// 因此这里集中一份实现，各容器方法退化为一行转发。
//
//   rt_coll_sameBox  装箱值相等（字符串按内容比较）
//   rt_coll_hashStr  字符串对象 → FNV-1a 哈希
//   rt_coll_hashBox  装箱值 → 哈希
// ============================================================================

/* 装箱值相等：tag 必须相同；引用值先比地址，字符串再按内容比 */
export function rt_coll_sameBox(a: int, b: int): bool {
    var ta = Memory.load(a, 0)
    var tb = Memory.load(b, 0)
    if ta != tb {
        return false
    }
    var va = Memory.load(a, 8)
    var vb = Memory.load(b, 8)
    if va == vb {
        return true
    }
    if ta == RtTag.Ref && va != 0 && vb != 0 &&
       Memory.load(va, RtOff.Kind) == RtKind.String &&
       Memory.load(vb, RtOff.Kind) == RtKind.String {
        return rt_string_eq(va, vb) != 0
    }
    return false
}

/* 字符串对象 → FNV-1a（按 UTF-8 字节） */
export function rt_coll_hashStr(s: int): int {
    var n = Memory.load(s, RtOff.Len)
    var d = Memory.load(s, RtOff.Data)
    var h = 2166136261
    var i = 0
    while i < n {
        h = (h * 16777619) + Memory.load8(d, i)
        i += 1
    }
    return h
}

/* 装箱值 → 哈希：nil 为 0，字符串按内容，其余按载荷混合 */
export function rt_coll_hashBox(b: int): int {
    var t = Memory.load(b, 0)
    var v = Memory.load(b, 8)
    if t == RtTag.Nil {
        return 0
    }
    if t == RtTag.Ref {
        if v != 0 && Memory.load(v, RtOff.Kind) == RtKind.String {
            return rt_coll_hashStr(v)
        }
        return v
    }
    return v * 31
}
