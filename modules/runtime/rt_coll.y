// ============================================================================
// YI 运行时（YI 语言实现）—— 容器：Array / Map / Set / Buffer / Bytes / Error / Event
//
// 全部使用统一对象布局（见 rt_core.y）：
//   kind 2=Array 3=Map 4=Set 5=Buffer 6=Bytes 8=Error 9=Event
//   Array：len/cap，data 指向 len 个 16 字节装箱值
//   Map/Set：len/cap，data 指向 cap 个 32 字节条目（键装箱 + 值装箱；空条目标记为 -1）
//   Buffer/Bytes：len/cap，data 指向字节缓冲
// ============================================================================

/* ---------------------------------------------------------------- 装箱相等 */

function rt_box_eq(a: int, b: int): int {
    var ta = Memory.load(a, 0)
    var tb = Memory.load(b, 0)
    if ta != tb {
        return 0
    }
    var va = Memory.load(a, 8)
    var vb = Memory.load(b, 8)
    if ta == 5 {
        if va == vb {
            return 1
        }
        if va != 0 && vb != 0 && Memory.load(va, 24) == 1 && Memory.load(vb, 24) == 1 {
            return rt_string_eq(va, vb)
        }
        return 0
    }
    if va == vb {
        return 1
    }
    return 0
}

function rt_box_hash(b: int): int {
    var t = Memory.load(b, 0)
    var v = Memory.load(b, 8)
    if t == 0 {
        return 0
    }
    if t == 5 {
        if v != 0 && Memory.load(v, 24) == 1 {
            /* 字符串：FNV-1a */
            var n = Memory.load(v, 32)
            var d = Memory.load(v, 48)
            var h = 2166136261
            var i = 0
            while i < n {
                h = (h * 16777619) + Memory.load8(d, i)
                i += 1
            }
            return h
        }
        return v
    }
    return v * 31
}

/* ---------------------------------------------------------------- Array */

function rt_array_new(): int {
    var o = new RtObj()
    o.kind = 2
    o.len = 0
    o.cap = 0
    o.data = 0
    return (int)o
}

function rt_array_len(a: int): int {
    if a == 0 {
        return 0
    }
    return Memory.load(a, 32)
}

function rt_arr_reserve(a: int, need: int): void {
    var cap = Memory.load(a, 40)
    if need <= cap {
        return
    }
    var nc = cap * 2
    if nc < 8 {
        nc = 8
    }
    while nc < need {
        nc = nc * 2
    }
    var nd = rt_alloc(nc * 16)
    var old = Memory.load(a, 48)
    var n = Memory.load(a, 32)
    if n > 0 && old != 0 {
        rt_memcpy(nd, old, n * 16)
    }
    if old != 0 {
        rt_plat_free(old)
    }
    Memory.store(a, 40, nc)
    Memory.store(a, 48, nd)
}

function rt_array_add(a: int, box: int): void {
    if a == 0 {
        return
    }
    var n = Memory.load(a, 32)
    rt_arr_reserve(a, n + 1)
    rt_box_copy(Memory.load(a, 48) + n * 16, box)
    Memory.store(a, 32, n + 1)
}

function rt_array_get_box(a: int, i: int): int {
    if a == 0 {
        return rt_nil_box()
    }
    var n = Memory.load(a, 32)
    if i < 0 || i >= n {
        return rt_nil_box()
    }
    return Memory.load(a, 48) + i * 16
}

function rt_array_set(a: int, i: int, box: int): void {
    if a == 0 {
        return
    }
    var n = Memory.load(a, 32)
    if i < 0 || i >= n {
        return
    }
    rt_box_copy(Memory.load(a, 48) + i * 16, box)
}

function rt_array_insert(a: int, i: int, box: int): void {
    if a == 0 {
        return
    }
    var n = Memory.load(a, 32)
    var pos = i
    if pos < 0 {
        pos = 0
    }
    if pos > n {
        pos = n
    }
    rt_arr_reserve(a, n + 1)
    var d = Memory.load(a, 48)
    var k = n
    while k > pos {
        rt_box_copy(d + k * 16, d + (k - 1) * 16)
        k -= 1
    }
    rt_box_copy(d + pos * 16, box)
    Memory.store(a, 32, n + 1)
}

function rt_array_remove(a: int, i: int): void {
    if a == 0 {
        return
    }
    var n = Memory.load(a, 32)
    if i < 0 || i >= n {
        return
    }
    var d = Memory.load(a, 48)
    var k = i
    while k + 1 < n {
        rt_box_copy(d + k * 16, d + (k + 1) * 16)
        k += 1
    }
    Memory.store(a, 32, n - 1)
}

function rt_array_clear(a: int): void {
    if a == 0 {
        return
    }
    Memory.store(a, 32, 0)
}

function rt_array_index_of(a: int, box: int): int {
    if a == 0 {
        return -1
    }
    var n = Memory.load(a, 32)
    var d = Memory.load(a, 48)
    var i = 0
    while i < n {
        if rt_box_eq(d + i * 16, box) == 1 {
            return i
        }
        i += 1
    }
    return -1
}

function rt_array_contains(a: int, box: int): int {
    if rt_array_index_of(a, box) >= 0 {
        return 1
    }
    return 0
}

/* Array.from(src)：src 是装箱后的数组对象 */
function rt_array_from(v: int): int {
    var arr = rt_array_new()
    if v == 0 {
        return arr
    }
    var tag = Memory.load(v, 0)
    if tag != 5 {
        return arr
    }
    var src = Memory.load(v, 8)
    if src == 0 || Memory.load(src, 24) != 2 {
        return arr
    }
    var n = Memory.load(src, 32)
    var d = Memory.load(src, 48)
    var i = 0
    while i < n {
        rt_array_add(arr, d + i * 16)
        i += 1
    }
    return arr
}

/* ---------------------------------------------------------------- Map */

function rt_map_new(): int {
    var o = new RtObj()
    o.kind = 3
    return (int)o
}

function rt_map_len(m: int): int {
    if m == 0 {
        return 0
    }
    return Memory.load(m, 32)
}

function rt_map_slot(m: int, kb: int): int {
    var cap = Memory.load(m, 40)
    if cap == 0 {
        return -1
    }
    var d = Memory.load(m, 48)
    var start = rt_box_hash(kb) - (rt_box_hash(kb) / cap) * cap
    if start < 0 {
        start = 0 - start
    }
    var i = start
    var probes = 0
    while probes < cap {
        var e = d + i * 32
        if Memory.load(e, 0) == -1 {
            return i
        }
        if rt_box_eq(e, kb) == 1 {
            return i
        }
        i += 1
        if i >= cap {
            i = 0
        }
        probes += 1
    }
    return -1
}

function rt_map_find(m: int, kb: int): int {
    var cap = Memory.load(m, 40)
    if cap == 0 {
        return -1
    }
    var d = Memory.load(m, 48)
    var hv = rt_box_hash(kb)
    var start = hv - (hv / cap) * cap
    if start < 0 {
        start = 0 - start
    }
    var i = start
    var probes = 0
    while probes < cap {
        var e = d + i * 32
        var tag = Memory.load(e, 0)
        if tag == -1 {
            return -1
        }
        if rt_box_eq(e, kb) == 1 {
            return i
        }
        i += 1
        if i >= cap {
            i = 0
        }
        probes += 1
    }
    return -1
}

/* 扩容：重新哈希全部条目（cap 翻倍） */
function rt_map_grow(m: int): void {
    var cap = Memory.load(m, 40)
    var nc = cap * 2
    if nc < 16 {
        nc = 16
    }
    var old = Memory.load(m, 48)
    var oldCap = cap
    var nd = rt_alloc(nc * 32)
    var i = 0
    while i < nc {
        Memory.store(nd, i * 32, -1)
        i += 1
    }
    Memory.store(m, 40, nc)
    Memory.store(m, 48, nd)
    i = 0
    while i < oldCap {
        var e = old + i * 32
        if Memory.load(e, 0) != -1 {
            var slot = rt_map_slot(m, e)
            if slot >= 0 {
                rt_box_copy(nd + slot * 32, e)
                rt_box_copy(nd + slot * 32 + 16, e + 16)
            }
        }
        i += 1
    }
    if old != 0 {
        rt_plat_free(old)
    }
}

function rt_map_set(m: int, kb: int, vb: int): void {
    if m == 0 {
        return
    }
    var cap = Memory.load(m, 40)
    var n = Memory.load(m, 32)
    if cap == 0 || n * 2 >= cap {
        rt_map_grow(m)
        cap = Memory.load(m, 40)
    }
    var slot = rt_map_find(m, kb)
    if slot >= 0 {
        var e0 = Memory.load(m, 48) + slot * 32
        rt_box_copy(e0 + 16, vb)
        return
    }
    slot = rt_map_slot(m, kb)
    if slot < 0 {
        return
    }
    var e = Memory.load(m, 48) + slot * 32
    rt_box_copy(e, kb)
    rt_box_copy(e + 16, vb)
    Memory.store(m, 32, n + 1)
}

function rt_map_get_box(m: int, kb: int): int {
    if m == 0 {
        return rt_nil_box()
    }
    var slot = rt_map_find(m, kb)
    if slot < 0 {
        return rt_nil_box()
    }
    return Memory.load(m, 48) + slot * 32 + 16
}

function rt_map_has(m: int, kb: int): int {
    if m == 0 {
        return 0
    }
    if rt_map_find(m, kb) >= 0 {
        return 1
    }
    return 0
}

function rt_map_delete(m: int, kb: int): void {
    if m == 0 {
        return
    }
    var slot = rt_map_find(m, kb)
    if slot < 0 {
        return
    }
    var e = Memory.load(m, 48) + slot * 32
    Memory.store(e, 0, -1)
    Memory.store(m, 32, Memory.load(m, 32) - 1)
}

function rt_map_clear(m: int): void {
    if m == 0 {
        return
    }
    var cap = Memory.load(m, 40)
    var d = Memory.load(m, 48)
    var i = 0
    while i < cap {
        Memory.store(d, i * 32, -1)
        i += 1
    }
    Memory.store(m, 32, 0)
}

function rt_map_keys(m: int): int {
    var arr = rt_array_new()
    if m == 0 {
        return arr
    }
    var cap = Memory.load(m, 40)
    var d = Memory.load(m, 48)
    var i = 0
    while i < cap {
        if Memory.load(d, i * 32) != -1 {
            rt_array_add(arr, d + i * 32)
        }
        i += 1
    }
    return arr
}

function rt_map_values(m: int): int {
    var arr = rt_array_new()
    if m == 0 {
        return arr
    }
    var cap = Memory.load(m, 40)
    var d = Memory.load(m, 48)
    var i = 0
    while i < cap {
        if Memory.load(d, i * 32) != -1 {
            rt_array_add(arr, d + i * 32 + 16)
        }
        i += 1
    }
    return arr
}

/* ---------------------------------------------------------------- Set */

function rt_set_new(): int {
    var o = new RtObj()
    o.kind = 4
    return (int)o
}

function rt_set_add(s: int, box: int): void {
    if s == 0 {
        return
    }
    var nilb = rt_nil_box()
    rt_map_set(s, box, nilb)
}

function rt_set_remove(s: int, box: int): void {
    rt_map_delete(s, box)
}

function rt_set_has(s: int, box: int): int {
    return rt_map_has(s, box)
}

function rt_set_clear(s: int): void {
    rt_map_clear(s)
}

function rt_set_len(s: int): int {
    return rt_map_len(s)
}

function rt_set_values(s: int): int {
    return rt_map_keys(s)
}

/* Set.from(src)：src 是装箱后的数组对象 */
function rt_set_from(v: int): int {
    var st = rt_set_new()
    var arr = rt_array_from(v)
    var n = rt_array_len(arr)
    var d = Memory.load(arr, 48)
    var i = 0
    while i < n {
        rt_set_add(st, d + i * 16)
        i += 1
    }
    return st
}

/* ---------------------------------------------------------------- Buffer */

function rt_buffer_new(): int {
    var o = new RtObj()
    o.kind = 5
    return (int)o
}

function rt_buf_reserve(b: int, need: int): void {
    var cap = Memory.load(b, 40)
    if need <= cap {
        return
    }
    var nc = cap * 2
    if nc < 16 {
        nc = 16
    }
    while nc < need {
        nc = nc * 2
    }
    var nd = rt_alloc(nc)
    var n = Memory.load(b, 32)
    var old = Memory.load(b, 48)
    if n > 0 && old != 0 {
        rt_memcpy(nd, old, n)
    }
    if old != 0 {
        rt_plat_free(old)
    }
    Memory.store(b, 40, nc)
    Memory.store(b, 48, nd)
}

function rt_buffer_len(b: int): int {
    if b == 0 {
        return 0
    }
    return Memory.load(b, 32)
}

function rt_buffer_write_u8(b: int, v: int): void {
    var n = Memory.load(b, 32)
    rt_buf_reserve(b, n + 1)
    Memory.store8(Memory.load(b, 48), n, v & 255)
    Memory.store(b, 32, n + 1)
}

function rt_buffer_write_u16(b: int, v: int): void {
    rt_buffer_write_u8(b, v & 255)
    rt_buffer_write_u8(b, (v >> 8) & 255)
}

function rt_buffer_write_u32(b: int, v: int): void {
    rt_buffer_write_u8(b, v & 255)
    rt_buffer_write_u8(b, (v >> 8) & 255)
    rt_buffer_write_u8(b, (v >> 16) & 255)
    rt_buffer_write_u8(b, (v >> 24) & 255)
}

function rt_buffer_write_u64(b: int, v: int): void {
    rt_buffer_write_u32(b, v & 4294967295)
    rt_buffer_write_u32(b, (v >> 32) & 4294967295)
}

function rt_buffer_get_u8(b: int, off: int): int {
    var n = Memory.load(b, 32)
    if off < 0 || off >= n {
        return 0
    }
    return Memory.load8(Memory.load(b, 48), off)
}

function rt_buffer_get_u16(b: int, off: int): int {
    return rt_buffer_get_u8(b, off) + rt_buffer_get_u8(b, off + 1) * 256
}

function rt_buffer_get_u32(b: int, off: int): int {
    return rt_buffer_get_u16(b, off) + rt_buffer_get_u16(b, off + 2) * 65536
}

function rt_buffer_get_u64(b: int, off: int): int {
    var lo = rt_buffer_get_u32(b, off)
    var hi = rt_buffer_get_u32(b, off + 4)
    return lo + hi * 4294967296
}

function rt_buffer_set_u8(b: int, off: int, v: int): void {
    var n = Memory.load(b, 32)
    if off < 0 || off >= n {
        return
    }
    Memory.store8(Memory.load(b, 48), off, v & 255)
}

function rt_buffer_set_u16(b: int, off: int, v: int): void {
    rt_buffer_set_u8(b, off, v & 255)
    rt_buffer_set_u8(b, off + 1, (v >> 8) & 255)
}

function rt_buffer_set_u32(b: int, off: int, v: int): void {
    rt_buffer_set_u8(b, off, v & 255)
    rt_buffer_set_u8(b, off + 1, (v >> 8) & 255)
    rt_buffer_set_u8(b, off + 2, (v >> 16) & 255)
    rt_buffer_set_u8(b, off + 3, (v >> 24) & 255)
}

function rt_buffer_set_u64(b: int, off: int, v: int): void {
    rt_buffer_set_u32(b, off, v & 4294967295)
    rt_buffer_set_u32(b, off + 4, (v >> 32) & 4294967295)
}

function rt_buffer_clear(b: int): void {
    Memory.store(b, 32, 0)
}

function rt_buffer_resize(b: int, n: int): void {
    var cnt = n
    if cnt < 0 {
        cnt = 0
    }
    rt_buf_reserve(b, cnt)
    var old = Memory.load(b, 32)
    var d = Memory.load(b, 48)
    if cnt > old {
        var i = old
        while i < cnt {
            Memory.store8(d, i, 0)
            i += 1
        }
    }
    Memory.store(b, 32, cnt)
}

function rt_buffer_append_bytes(dst: int, src: int, srcOff: int, len: int): void {
    if dst == 0 || src == 0 || len <= 0 {
        return
    }
    var sn = Memory.load(src, 32)
    var sl = len
    var so = srcOff
    if so < 0 {
        so = 0
    }
    if so + sl > sn {
        sl = sn - so
    }
    if sl <= 0 {
        return
    }
    var n = Memory.load(dst, 32)
    rt_buf_reserve(dst, n + sl)
    rt_memcpy(Memory.load(dst, 48) + n, Memory.load(src, 48) + so, sl)
    Memory.store(dst, 32, n + sl)
}

function rt_buffer_text_at(b: int, off: int, len: int): int {
    var n = Memory.load(b, 32)
    var st = off
    var ln = len
    if st < 0 {
        st = 0
    }
    if st >= n || ln <= 0 {
        return ""
    }
    if st + ln > n {
        ln = n - st
    }
    var o = rt_str_alloc(ln)
    rt_memcpy(Memory.load(o, 48), Memory.load(b, 48) + st, ln)
    return o
}

/* ---------------------------------------------------------------- Bytes */

function rt_bytes_new(n: int): int {
    var o = new RtObj()
    o.kind = 6
    var cnt = n
    if cnt < 0 {
        cnt = 0
    }
    o.len = cnt
    o.cap = cnt
    if cnt > 0 {
        o.data = rt_alloc(cnt)
        var i = 0
        while i < cnt {
            Memory.store8(o.data, i, 0)
            i += 1
        }
    }
    return (int)o
}

function rt_bytes_len(o: int): int {
    if o == 0 {
        return 0
    }
    return Memory.load(o, 32)
}

function rt_bytes_get(o: int, i: int): int {
    var n = Memory.load(o, 32)
    if i < 0 || i >= n {
        return 0
    }
    return Memory.load8(Memory.load(o, 48), i)
}

function rt_bytes_set(o: int, i: int, v: int): void {
    var n = Memory.load(o, 32)
    if i < 0 || i >= n {
        return
    }
    Memory.store8(Memory.load(o, 48), i, v - (v / 256) * 256)
}

/* Bytes.fromString：把字符串的字节复制成 Bytes */
function rt_bytes_from(s: int): int {
    var n = rt_string_len(s)
    var o = rt_bytes_new(n)
    if n > 0 {
        rt_memcpy(Memory.load(o, 48), Memory.load(s, 48), n)
    }
    return o
}

/* ---------------------------------------------------------------- Error */

function rt_error_new(desc: int, msg: int): int {
    var o = new RtObj()
    o.kind = 8
    o.len = msg
    o.aux = desc
    return (int)o
}

function rt_error_message(e: int): int {
    if e == 0 {
        return ""
    }
    return Memory.load(e, 32)
}

/* ---------------------------------------------------------------- Event */

function rt_event_new(): int {
    var o = new RtObj()
    o.kind = 9
    o.aux = 0
    return (int)o
}

function rt_event_set(e: int): void {
    Memory.store(e, 56, 1)
}

function rt_event_reset(e: int): void {
    Memory.store(e, 56, 0)
}

function rt_event_is_set(e: int): int {
    if Memory.load(e, 56) != 0 {
        return 1
    }
    return 0
}

/* 等待信号：轮询 + Sleep（单线程运行时的简单实现） */
function rt_event_wait(e: int): void {
    while Memory.load(e, 56) == 0 {
        rt_plat_sleep(1)
    }
}
