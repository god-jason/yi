// ============================================================================
// YI 运行时（YI 语言实现）—— 对象分配
//
// 对象分配、错误类型描述符登记。类型判定（接口表 / is / as）与 kind 常量
// 在 type.y。
// 类型描述符：type/kind/parent/ifaceId/size/itab/meta...
// ============================================================================

/* ---------------------------------------------------------------- 对象模型 */

export function rt_new_object(desc: int): int {
    var sz = 32
    if desc != 0 {
        sz = rt_mem_load(desc, 24)
    }
    if sz < 24 {
        sz = 32
    }
    var p = rt_alloc(sz)
    rt_mem_store(p, 0, desc)
    rt_mem_store(p, 8, 1)
    rt_mem_store(p, 16, 0)
    /* 字段清零：块可能来自空闲链表（里面有上一个对象的残值），
     * 字段赋值会"释放旧值"，残值被当成对象指针释放就会误杀别的对象。 */
    if sz > 24 {
        rt_memset(p + 24, 0, sz - 24)
    }
    /* 标记为"对象块"：rt_retain/rt_release 只认这个标记 */
    rt_mem_store(p - 16, 8, RT_OBJ_MAGIC)
    /* --memleak：登记描述符，泄漏报告据此安全打印类名 */
    if g_memleak != 0 && desc != 0 {
        rt_desc_add(desc)
    }
    return p
}

/* C 字符串 → YI 字符串 */
export function rt_cstr_str(p: int): string {
    if p == 0 {
        return ""
    }
    return String.fromCStringN(p, rt_strlen(p))
}

export function rt_set_error_descs(a: int, b: int, c: int, d: int, e: int, f: int): void {
    g_err_runtime = a
    g_err_range = b
    g_err_type = c
    g_err_assert = d
    g_err_io = e
    g_err_overflow = f
}
