// ============================================================================
// YI 标准库 —— reflect/rt_meta：反射的运行时支撑（元数据读取与字段读写）
//
// 编译期：@meta 标注的 class/struct 生成元数据表（codegen 的 genMeta）：
//   [0] 字段数  [8] 类型名(cstr)  [16] 字段表
//   字段表每项 40 字节：名字(cstr) 标签 元素标签 元素2标签(Map 的值) 偏移
// 元数据指针挂在类型描述符的 [64] 槽，本文件的 rt_meta_* 负责读取与读写字段。
//
// 对外的用户接口（meta_*）在 meta.y，JSON/YAML 编解码在 reflect.y。
// 这里只依赖 runtime 包导出的 rt_retain 与 String.fromCString / Memory 原语。
// ============================================================================

/* ---------------------------------------------------------------- 元数据访问 */

/* 对象 → 元数据（没有 @meta 返回 0） */
export function rt_meta_of(obj: int): int {
    if obj == 0 {
        return 0
    }
    var d = *((Ptr<int>)((int)obj + 0))
    if d == 0 {
        return 0
    }
    return *((Ptr<int>)((int)d + 64))
}

export function rt_meta_count(m: int): int {
    if m == 0 {
        return 0
    }
    return *((Ptr<int>)((int)m + 0))
}

export function rt_meta_name(m: int): string {
    if m == 0 {
        return ""
    }
    var p = *((Ptr<int>)((int)m + 8))
    if p == 0 {
        return ""
    }
    return String.fromCString(p)
}

/* 第 i 个字段记录的地址（内部）；每项 40 字节：
 *   名字(cstr) / 标签 / 元素标签 / 元素2标签(Map 的值) / 偏移 */
function rt_meta_fld(m: int, i: int): int {
    if m == 0 {
        return 0
    }
    var n = *((Ptr<int>)((int)m + 0))
    if i < 0 || i >= n {
        return 0
    }
    return *((Ptr<int>)((int)m + 16)) + i * 40
}

export function rt_meta_field_name(m: int, i: int): string {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return ""
    }
    var p = *((Ptr<int>)((int)f + 0))
    if p == 0 {
        return ""
    }
    return String.fromCString(p)
}

export function rt_meta_field_tag(m: int, i: int): int {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 9
    }
    return *((Ptr<int>)((int)f + 8))
}

export function rt_meta_field_elem(m: int, i: int): int {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 9
    }
    return *((Ptr<int>)((int)f + 16))
}

export function rt_meta_field_elem2(m: int, i: int): int {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 9
    }
    return *((Ptr<int>)((int)f + 24))
}

export function rt_meta_field_off(m: int, i: int): int {
    var f = rt_meta_fld(m, i)
    if f == 0 {
        return 0
    }
    return *((Ptr<int>)((int)f + 32))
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
    return *((Ptr<int>)((int)obj + (*((Ptr<int>)((int)f + 32)))))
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
    *((Ptr<int>)((int)obj + (*((Ptr<int>)((int)f + 32))))) = v
}

/* 按名字找字段下标（找不到返回 -1） */
export function rt_meta_index_of(m: int, name: string): int {
    if m == 0 {
        return -1
    }
    var n = *((Ptr<int>)((int)m + 0))
    var i = 0
    while i < n {
        if rt_meta_field_name(m, i) == name {
            return i
        }
        i += 1
    }
    return -1
}
