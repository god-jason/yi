// ============================================================================
// YI 运行时 —— 系统公共部分：数字格式化 / 时间格式化 / 数字包装
//
// 与操作系统无关的工具函数集中在这里；真正碰系统的部分由平台文件提供：
//   rt_sys_windows.y ：msvcrt / kernel32 导入（fopen / time / rand / math ...）
//   rt_sys_linux.y   ：原始系统调用（open / clock_gettime / mmap ...）
//
// 平台文件需要提供：
//   rt_file_exists / read_all_path / write_text / append_text / remove / size
//   rt_file_read_bytes / write_bytes / append_bytes
//   rt_os_getenv / getcwd / getpid / exit / run / mkdir / setenv
//   rt_time_seconds / rt_localtime
//   rt_rand_seed / rt_rand_next
//   （数学函数见 modules/math/math*.y，不再由运行时提供）
// ============================================================================

/* 字符串 → C 字符串指针（内部数据以 0 结尾） */
export function rt_cstr(s: int): int {
    if s == 0 {
        return rt_alloc(1)
    }
    return rt_mem_load(s, 48)
}

/* 两位/四位补零输出到缓冲 */
export function rt_put_num(buf: int, at: int, v: int, width: int): int {
    var p = at
    var div = 1
    var i = 1
    while i < width {
        div = div * 10
        i += 1
    }
    while div > 0 {
        var d = v / div
        rt_mem_store8(buf, p, 48 + (d - (d / 10) * 10))
        p += 1
        v = v - d * div
        div = div / 10
    }
    return p
}

/* 读 32 位有符号字段（rt_mem_load 是 8 字节读，C 结构体字段只占 4 字节） */
export function rt_ld32(p: int, off: int): int {
    var v = rt_mem_load(p, off) & 4294967295
    if v > 2147483647 {
        return v - 4294967296
    }
    return v
}

/* 当前时间（毫秒），基于平台给的秒级时间 */
export function rt_time_now(): int {
    return rt_time_seconds() * 1000
}

/* 支持 %Y %y %m %d %H %M %S %j %e，其余原样输出 */
export function rt_time_format(ts: int, fmt: int): string {
    var t = ts / 1000
    var tm = rt_localtime(t)
    if tm == 0 {
        return ""
    }
    var buf = rt_alloc(512)
    var o = 0
    var fmtStr = rt_mem_as_string(fmt)
    var n = fmtStr.length
    var f = rt_mem_load(fmt, 48)
    var i = 0
    while i < n && o < 500 {
        var c = rt_mem_load8(f, i)
        if c != 37 {
            rt_mem_store8(buf, o, c)
            o += 1
            i += 1
        } else {
            i += 1
            if i >= n {
                break
            }
            var e = rt_mem_load8(f, i)
            if e == 89 {
                /* %Y：四位年 */
                o = rt_put_num(buf, o, rt_ld32(tm, 20) + 1900, 4)
            } else if e == 121 {
                o = rt_put_num(buf, o, (rt_ld32(tm, 20) + 1900) - ((rt_ld32(tm, 20) + 1900) / 100) * 100, 2)
            } else if e == 109 {
                o = rt_put_num(buf, o, rt_ld32(tm, 16) + 1, 2)
            } else if e == 100 {
                o = rt_put_num(buf, o, rt_ld32(tm, 12), 2)
            } else if e == 72 {
                o = rt_put_num(buf, o, rt_ld32(tm, 8), 2)
            } else if e == 77 {
                o = rt_put_num(buf, o, rt_ld32(tm, 4), 2)
            } else if e == 83 {
                o = rt_put_num(buf, o, rt_ld32(tm, 0), 2)
            } else if e == 106 {
                o = rt_put_num(buf, o, rt_ld32(tm, 28) + 1, 3)
            } else if e == 101 {
                o = rt_put_num(buf, o, rt_ld32(tm, 12), 2)
            } else {
                rt_mem_store8(buf, o, e)
                o += 1
            }
            i += 1
        }
    }
    return String.fromCStringN(buf, o)
}

export function rt_timer_sleep(ms: int): int {
    rt_plat_sleep(ms)
    return 0
}

/* ---------------------------------------------------------------- 数字 */

export function rt_number_parse_int(s: int): int {
    var st = rt_mem_as_string(s)
    return st.toInt()
}

export function rt_number_parse_float(s: int): float {
    var st = rt_mem_as_string(s)
    return st.toFloat()
}

export function rt_number_to_string(v: int): int {
    return String.fromInt(v)
}
