// ============================================================================
// YI 标准库 —— reflect/rt_meta：反射的运行时支撑（元数据读取与字段读写）
//
// 编译期：@meta 标注的 class/struct 生成元数据表（codegen 的 genMeta）：
//   [0] 字段数  [8] 类型名(cstr)  [16] 字段表
//   字段表每项 40 字节：名字(cstr) 标签 元素标签 元素2标签(Map 的值) 偏移
// 元数据指针挂在类型描述符的 [64] 槽，本文件的 rt_meta_* 负责读取与读写字段。
//
// 对外的用户接口（meta_*）在 meta.y，JSON/YAML 编解码在 reflect.y。
// 这里只依赖 runtime 包导出的 rt_cstr_str / rt_retain 与 Memory 原语。
// ============================================================================

/* ---------------------------------------------------------------- 元数据访问 */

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
