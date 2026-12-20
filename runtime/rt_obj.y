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
    return p
}

/* 引用计数保留：ARC 尚未接入代码生成，当前为空实现（对象生命周期 = 进程） */
export function rt_retain(o: int): void {
}

/* 引用计数释放：同 rt_retain，ARC 未启用时为空操作 */
export function rt_release(o: int): void {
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

