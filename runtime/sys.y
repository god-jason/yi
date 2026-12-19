// ============================================================================
// YI 运行时 —— 系统公共部分：数字格式化 / 时间格式化 / 数学与数字包装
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
//   rt_math_floor / ceil / sqrt / pow / sin / cos / tan / log / log10 / exp
// ============================================================================

/* 字符串 → C 字符串指针（内部数据以 0 结尾） */
export function rt_cstr(s: int): int {
    if s == 0 {
        return rt_alloc(1)
    }
    return Memory.load(s, 48)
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
        Memory.store8(buf, p, 48 + (d - (d / 10) * 10))
        p += 1
        v = v - d * div
        div = div / 10
    }
    return p
}

/* 读 32 位有符号字段（Memory.load 是 8 字节读，C 结构体字段只占 4 字节） */
export function rt_ld32(p: int, off: int): int {
    var v = Memory.load(p, off) & 4294967295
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
export function rt_time_format(ts: int, fmt: int): int {
    var t = ts / 1000
    var tm = rt_localtime(t)
    if tm == 0 {
        return ""
    }
    var buf = rt_alloc(512)
    var o = 0
    var n = rt_string_len(fmt)
    var f = Memory.load(fmt, 48)
    var i = 0
    while i < n && o < 500 {
        var c = Memory.load8(f, i)
        if c != 37 {
            Memory.store8(buf, o, c)
            o += 1
            i += 1
        } else {
            i += 1
            if i >= n {
                break
            }
            var e = Memory.load8(f, i)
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
                Memory.store8(buf, o, e)
                o += 1
            }
            i += 1
        }
    }
    return rt_str_from_cstr(buf, o)
}

export function rt_timer_sleep(ms: int): int {
    rt_plat_sleep(ms)
    return 0
}

/* ---------------------------------------------------------------- 数学 */

export function rt_math_abs(v: int): int {
    if v < 0 {
        return 0 - v
    }
    return v
}

export function rt_math_min(a: int, b: int): int {
    if a < b {
        return a
    }
    return b
}

export function rt_math_max(a: int, b: int): int {
    if a > b {
        return a
    }
    return b
}

export function rt_math_round(v: float): float {
    return rt_math_floor(v + 0.5)
}

export function rt_math_clamp(v: float, lo: float, hi: float): float {
    if v < lo {
        return lo
    }
    if v > hi {
        return hi
    }
    return v
}

export function rt_math_random(): float {
    if g_rand_seeded == 0 {
        g_rand_seeded = 1
        rt_rand_seed(rt_time_seconds())
    }
    return (float)rt_rand_next() / 2147483647.0
}

/* ---------------------------------------------------------------- 数字 */

export function rt_number_parse_int(s: int): int {
    return rt_string_to_int(s)
}

export function rt_number_parse_float(s: int): float {
    return rt_string_to_float(s)
}

export function rt_number_to_string(v: int): int {
    return rt_string_from_i64(v)
}
