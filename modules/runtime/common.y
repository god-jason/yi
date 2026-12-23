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

/* ==================================================== 容器操作（编译器入口）
 * 编译器把 v[i] / v[i]=x / v.add(x) / m[k] / m[k]=x / m.has(k) 降级成下面这些
 * 普通函数调用，不再内联机器码。布局规则因此只有运行时这一份：
 *
 *   Vector：flags@16=Kind.Vector  kind@24=2  len@32  cap@40  data@48
 *           esz@56（元素字节宽度，16 = 整箱）  etag@64（元素装箱标签）
 *   Map   ：flags@16=Kind.Map     kind@24=3  len@32  cap@40  data@48
 *           槽 32 字节：key_tag@0 key@8 val_tag@16 val@24，空槽 key_tag = -1
 *
 * 与 vector.y / map.y 的方法体逐行对应（同一套扩容与探测规则），
 * 改动其中一处必须同步另一处，否则内联路径与库路径又会脱节。 */

/* 元素宽度归一化：未初始化（0）或非法的 esz 一律按 16 字节整箱处理并回写，
 * 免得后面调用 Vector 的方法时又看到 0。 */
export function rt_vec_esz(v: int): int {
    var esz = *((Ptr<int>)((int)v + Off.ESz))
    if esz != 1 && esz != 2 && esz != 4 && esz != 8 && esz != 16 {
        esz = 16
        *((Ptr<int>)((int)v + Off.ESz)) = 16
    }
    return esz
}

export function rt_vec_len(v: int): int {
    if v == 0 {
        return 0
    }
    return *((Ptr<int>)((int)v + Off.Len))
}

/* v[i]：返回载荷（借用语义，不 retain；越界返回 0，与旧内联读一致） */
export function rt_vec_get(v: int, index: int): int {
    if v == 0 {
        return 0
    }
    var n = *((Ptr<int>)((int)v + Off.Len))
    if index < 0 || index >= n {
        return 0
    }
    var esz = rt_vec_esz(v)
    var d = *((Ptr<int>)((int)v + Off.Data))
    var e = d + index * esz
    if esz == 16 {
        return *((Ptr<int>)((int)e + 8))
    }
    return rt_coll_elem_load(e, esz, *((Ptr<int>)((int)v + Off.ETag)))
}

/* v[i] = x：按 esz 写入；引用载荷由容器 retain 一次（与 Vector.set 一致） */
export function rt_vec_set(v: int, index: int, value: int, tag: int): void {
    if v == 0 {
        return
    }
    var n = *((Ptr<int>)((int)v + Off.Len))
    if index < 0 || index >= n {
        return
    }
    var esz = rt_vec_esz(v)
    var d = *((Ptr<int>)((int)v + Off.Data))
    var e = d + index * esz
    if esz == 16 {
        *((Ptr<int>)((int)e + 0)) = tag
        *((Ptr<int>)((int)e + 8)) = value
        rt_coll_retain_box(e)
        return
    }
    rt_coll_elem_store(e, value, esz, *((Ptr<int>)((int)v + Off.ETag)))
    if tag == Tag.Ref {
        rt_retain(value)
    }
}

/* v.add(x)：扩容与 Vector.reserve 完全一致（rt_alloc + memcpy）。
 * 注意不能用 realloc：运行时的分配器不是 malloc，realloc 会破坏堆。 */
export function rt_vec_add(v: int, value: int, tag: int): void {
    if v == 0 {
        return
    }
    var n = *((Ptr<int>)((int)v + Off.Len))
    var cap = *((Ptr<int>)((int)v + Off.Cap))
    var esz = rt_vec_esz(v)
    if n >= cap {
        var nc = cap * 2
        if nc < 8 {
            nc = 8
        }
        var old = *((Ptr<int>)((int)v + Off.Data))
        var nd = rt_alloc(nc * esz)
        if n > 0 && old != 0 {
            memcpy(nd, old, n * esz)
        }
        if old != 0 {
            rt_free(old)
        }
        *((Ptr<int>)((int)v + Off.Cap)) = nc
        *((Ptr<int>)((int)v + Off.Data)) = nd
    }
    var d = *((Ptr<int>)((int)v + Off.Data))
    var e = d + n * esz
    if esz == 16 {
        *((Ptr<int>)((int)e + 0)) = tag
        *((Ptr<int>)((int)e + 8)) = value
        rt_coll_retain_box(e)
    } else {
        rt_coll_elem_store(e, value, esz, *((Ptr<int>)((int)v + Off.ETag)))
        if tag == Tag.Ref {
            rt_retain(value)
        }
    }
    *((Ptr<int>)((int)v + Off.Len)) = n + 1
}

/* ---------------- Map：与 map.y 的 probe/grow/set 同规则 ---------------- */

/* 键哈希：nil 为 0，字符串按内容 FNV-1a，其余按载荷混合（同 rt_coll_hash_box） */
function rt_map_hash(key: int, key_tag: int): int {
    if key_tag == Tag.Nil {
        return 0
    }
    if key_tag == Tag.Ref {
        if key != 0 && *((Ptr<int>)((int)key + Off.Kind)) == Kind.String {
            return rt_coll_hash_str(key)
        }
        return key
    }
    return key * 31
}

/* 探测：返回 slot * 2 + 命中位；-1 表示表未分配或已满 */
function rt_map_probe(m: int, key: int, key_tag: int): int {
    var cap = *((Ptr<int>)((int)m + Off.Cap))
    if cap == 0 {
        return -1
    }
    var d = *((Ptr<int>)((int)m + Off.Data))
    var i = rt_map_hash(key, key_tag) & (cap - 1)
    var probes = 0
    while probes < cap {
        var e = d + i * 32
        var tag = *((Ptr<int>)((int)e + 0))
        if tag == -1 {
            return i * 2
        }
        if tag == key_tag {
            var ev = *((Ptr<int>)((int)e + 8))
            if ev == key {
                return i * 2 + 1
            }
            /* 只有两侧都是字符串对象时才按内容比较，避免把其它引用当字符串读 */
            if key_tag == Tag.Ref && ev != 0 && key != 0 &&
               *((Ptr<int>)((int)ev + Off.Kind)) == Kind.String &&
               *((Ptr<int>)((int)key + Off.Kind)) == Kind.String {
                if rt_mem_as_string(ev).equals(rt_mem_as_string(key)) {
                    return i * 2 + 1
                }
            }
        }
        i += 1
        if i >= cap {
            i = 0
        }
        probes += 1
    }
    return -1
}

/* 扩容：容量倍增，旧条目按新容量重新探测插入（与 Map.grow 一致） */
function rt_map_grow(m: int): void {
    var cap = *((Ptr<int>)((int)m + Off.Cap))
    var nc = cap * 2
    if nc < 16 {
        nc = 16
    }
    var old = *((Ptr<int>)((int)m + Off.Data))
    var nd = rt_alloc(nc * 32)
    var i = 0
    while i < nc {
        *((Ptr<int>)((int)nd + (i * 32) + 0)) = -1
        i += 1
    }
    *((Ptr<int>)((int)m + Off.Cap)) = nc
    *((Ptr<int>)((int)m + Off.Data)) = nd
    i = 0
    while i < cap {
        var e = old + i * 32
        if *((Ptr<int>)((int)e + 0)) != -1 {
            var key_tag = *((Ptr<int>)((int)e + 0))
            var slot = rt_map_probe(m, *((Ptr<int>)((int)e + 8)), key_tag) >> 1
            if slot >= 0 {
                coll_box_copy(nd + slot * 32, e)
                coll_box_copy(nd + slot * 32 + 16, e + 16)
            }
        }
        i += 1
    }
    if old != 0 {
        rt_free(old)
    }
}

/* new Map<K, V>()：空表（cap = 0），第一次写入时扩容 */
export function rt_map_new(): int {
    var m = rt_alloc(56)
    *((Ptr<int>)((int)m + Off.Flags)) = Kind.Map
    *((Ptr<int>)((int)m + Off.Kind)) = 3
    *((Ptr<int>)((int)m + Off.Len)) = 0
    *((Ptr<int>)((int)m + Off.Cap)) = 0
    *((Ptr<int>)((int)m + Off.Data)) = 0
    return m
}

/* m[k] / m.get(k)：返回值载荷（借用；未命中返回 0） */
export function rt_map_get(m: int, key: int, key_tag: int): int {
    if m == 0 {
        return 0
    }
    var pr = rt_map_probe(m, key, key_tag)
    if pr < 0 || (pr & 1) == 0 {
        return 0
    }
    var d = *((Ptr<int>)((int)m + Off.Data))
    var e = d + (pr >> 1) * 32
    return *((Ptr<int>)((int)e + 24))
}

/* m.has(k) */
export function rt_map_has(m: int, key: int, key_tag: int): int {
    if m == 0 {
        return 0
    }
    var pr = rt_map_probe(m, key, key_tag)
    if pr >= 0 && (pr & 1) == 1 {
        return 1
    }
    return 0
}

/* m.delete(k)：命中则把槽位标成空、归还键/值的计数并 len--，返回 1；未命中返回 0。
 * 与 Map.delete 的方法体等价，但键按"原始值 + tag"传入，避免泛型形参的装箱
 * 约定与方法调用点不一致（那样会把原始整数当指针解引用）。 */
export function rt_map_delete(m: int, key: int, key_tag: int): int {
    if m == 0 {
        return 0
    }
    var pr = rt_map_probe(m, key, key_tag)
    if pr < 0 || (pr & 1) == 0 {
        return 0
    }
    var d = *((Ptr<int>)((int)m + Off.Data))
    var e = d + (pr >> 1) * 32
    rt_coll_release_box(e)
    rt_coll_release_box(e + 16)
    *((Ptr<int>)((int)e + 0)) = -1
    var len = *((Ptr<int>)((int)m + Off.Len))
    *((Ptr<int>)((int)m + Off.Len)) = len - 1
    return 1
}

/* m[k] = v / m.set(k, v)：命中就改值，未命中找空槽插入并 len++ */export function rt_map_set(m: int, key: int, value: int, key_tag: int,
                           value_tag: int): void {
    if m == 0 {
        return
    }
    var cap0 = *((Ptr<int>)((int)m + Off.Cap))
    var len0 = *((Ptr<int>)((int)m + Off.Len))
    var cap = *((Ptr<int>)((int)m + Off.Cap))
    var len = *((Ptr<int>)((int)m + Off.Len))
    if cap == 0 || len * 2 >= cap {
        rt_map_grow(m)
    }
    var pr = rt_map_probe(m, key, key_tag)
    if pr < 0 {
        return
    }
    var d = *((Ptr<int>)((int)m + Off.Data))
    var e = d + (pr >> 1) * 32
    if (pr & 1) == 1 {
        *((Ptr<int>)((int)e + 16)) = value_tag
        *((Ptr<int>)((int)e + 24)) = value
        rt_coll_retain_box(e + 16)
        return
    }
    *((Ptr<int>)((int)e + 0)) = key_tag
    *((Ptr<int>)((int)e + 8)) = key
    *((Ptr<int>)((int)e + 16)) = value_tag
    *((Ptr<int>)((int)e + 24)) = value
    rt_coll_retain_box(e)
    rt_coll_retain_box(e + 16)
    *((Ptr<int>)((int)m + Off.Len)) = len + 1
}

/* ---------------------------------------------------- Map 遍历（for k, v in m）
 * 槽容量在对象头 +40，数据缓冲在 +48，每个槽 32 字节：
 * [0] 键标签（-1 表示空槽） [8] 键载荷 [16] 值标签 [24] 值载荷。
 * 取值都是借用语义（不 retain），与 rt_vec_get 一致。 */
export function rt_map_slot_count(m: int): int {
    if m == 0 {
        return 0
    }
    return *((Ptr<int>)((int)m + Off.Cap))
}

export function rt_map_slot_empty(m: int, i: int): bool {
    if m == 0 {
        return true
    }
    var d = *((Ptr<int>)((int)m + Off.Data))
    if d == 0 {
        return true
    }
    return *((Ptr<int>)((int)(d + i * 32) + 0)) == -1
}

export function rt_map_key_at(m: int, i: int): int {
    if m == 0 {
        return 0
    }
    var d = *((Ptr<int>)((int)m + Off.Data))
    if d == 0 {
        return 0
    }
    return *((Ptr<int>)((int)(d + i * 32) + 8))
}

export function rt_map_value_at(m: int, i: int): int {
    if m == 0 {
        return 0
    }
    var d = *((Ptr<int>)((int)m + Off.Data))
    if d == 0 {
        return 0
    }
    return *((Ptr<int>)((int)(d + i * 32) + 24))
}
