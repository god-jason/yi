// ============================================================================
// YI 运行时（YI 语言实现）—— 系统：文件 / 进程 / 时间 / 数学 / 数字
//
// 只通过 extern 声明的 msvcrt / kernel32 导出与操作系统交互。
// 文件路径与模式串在传给 C 之前取字符串的 data 指针（YI 字符串本身以 0 结尾）。
// ============================================================================

extern function fopen(path: int, mode: int): int
extern function fclose(fp: int): int
extern function fread(buf: int, sz: int, n: int, fp: int): int
extern function fwrite(buf: int, sz: int, n: int, fp: int): int
extern function fseek(fp: int, off: int, whence: int): int
extern function ftell(fp: int): int
extern function remove(path: int): int
extern function system(cmd: int): int
extern function _mkdir(path: int): int
extern function _putenv_s(name: int, value: int): int
extern function _getcwd(buf: int, n: int): int
extern function time(t: int): int
extern function _localtime64(t: int): int
extern function rand(): int
extern function srand(seed: int): void
extern function sqrt(x: float): float
extern function pow(x: float, y: float): float
extern function sin(x: float): float
extern function cos(x: float): float
extern function tan(x: float): float
extern function log(x: float): float
extern function log10(x: float): float
extern function exp(x: float): float
extern function floor(x: float): float
extern function ceil(x: float): float
extern function fabs(x: float): float
extern function getenv(name: int): int

/* 字符串 → C 字符串指针（内部数据以 0 结尾） */
function rt_cstr(s: int): int {
    if s == 0 {
        return rt_alloc(1)
    }
    return Memory.load(s, 48)
}

/* ---------------------------------------------------------------- 文件 */

function rt_file_exists(path: int): int {
    var fp = fopen(rt_cstr(path), rt_cstr("rb"))
    if fp == 0 {
        return 0
    }
    fclose(fp)
    return 1
}

function rt_file_read_all_path(path: int): int {
    var fp = fopen(rt_cstr(path), rt_cstr("rb"))
    if fp == 0 {
        return ""
    }
    fseek(fp, 0, 2)
    var n = ftell(fp)
    fseek(fp, 0, 0)
    if n < 0 {
        n = 0
    }
    var buf = rt_alloc(n + 1)
    var got = 0
    if n > 0 {
        got = fread(buf, 1, n, fp)
    }
    fclose(fp)
    Memory.store8(buf, got, 0)
    return rt_str_from_cstr(buf, got)
}

function rt_file_write_text(path: int, text: int): void {
    var fp = fopen(rt_cstr(path), rt_cstr("wb"))
    if fp == 0 {
        return
    }
    var n = rt_string_len(text)
    if n > 0 {
        fwrite(Memory.load(text, 48), 1, n, fp)
    }
    fclose(fp)
}

function rt_file_append_text(path: int, text: int): void {
    var fp = fopen(rt_cstr(path), rt_cstr("ab"))
    if fp == 0 {
        return
    }
    var n = rt_string_len(text)
    if n > 0 {
        fwrite(Memory.load(text, 48), 1, n, fp)
    }
    fclose(fp)
}

function rt_file_remove(path: int): int {
    if remove(rt_cstr(path)) == 0 {
        return 1
    }
    return 0
}

function rt_file_size(path: int): int {
    var fp = fopen(rt_cstr(path), rt_cstr("rb"))
    if fp == 0 {
        return -1
    }
    fseek(fp, 0, 2)
    var n = ftell(fp)
    fclose(fp)
    return n
}

function rt_file_read_bytes(path: int): int {
    var b = rt_buffer_new()
    var fp = fopen(rt_cstr(path), rt_cstr("rb"))
    if fp == 0 {
        return b
    }
    fseek(fp, 0, 2)
    var n = ftell(fp)
    fseek(fp, 0, 0)
    if n < 0 {
        n = 0
    }
    rt_buf_reserve(b, n + 1)
    var got = 0
    if n > 0 {
        got = fread(Memory.load(b, 48), 1, n, fp)
    }
    fclose(fp)
    Memory.store(b, 32, got)
    return b
}

function rt_file_write_bytes(path: int, buf: int): void {
    var fp = fopen(rt_cstr(path), rt_cstr("wb"))
    if fp == 0 {
        return
    }
    var n = Memory.load(buf, 32)
    if n > 0 {
        fwrite(Memory.load(buf, 48), 1, n, fp)
    }
    fclose(fp)
}

function rt_file_append_bytes(path: int, buf: int): void {
    var fp = fopen(rt_cstr(path), rt_cstr("ab"))
    if fp == 0 {
        return
    }
    var n = Memory.load(buf, 32)
    if n > 0 {
        fwrite(Memory.load(buf, 48), 1, n, fp)
    }
    fclose(fp)
}

/* ---------------------------------------------------------------- 进程 */

function rt_os_getenv(name: int): int {
    var p = getenv(rt_cstr(name))
    if p == 0 {
        return ""
    }
    return rt_string_new_static(p)
}

function rt_os_getcwd(): int {
    var buf = rt_alloc(1024)
    if _getcwd(buf, 1024) == 0 {
        return ""
    }
    return rt_string_new_static(buf)
}

function rt_os_getpid(): int {
    return GetCurrentProcessId()
}

function rt_os_exit(code: int): void {
    ExitProcess(code)
}

function rt_os_run(cmd: int): int {
    return system(rt_cstr(cmd))
}

function rt_os_mkdir(path: int): int {
    if _mkdir(rt_cstr(path)) == 0 {
        return 1
    }
    return 0
}

function rt_os_setenv(name: int, value: int): int {
    if _putenv_s(rt_cstr(name), rt_cstr(value)) == 0 {
        return 1
    }
    return 0
}

/* ---------------------------------------------------------------- 时间 */

function rt_time_now(): int {
    return time(0) * 1000
}

/* 两位/四位补零输出到缓冲 */
function rt_put_num(buf: int, at: int, v: int, width: int): int {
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
function rt_ld32(p: int, off: int): int {
    var v = Memory.load(p, off) & 4294967295
    if v > 2147483647 {
        return v - 4294967296
    }
    return v
}

/* 支持 %Y %y %m %d %H %M %S %j %e，其余原样输出 */
function rt_time_format(ts: int, fmt: int): int {
    var t = ts / 1000
    /* msvcrt 的 _localtime64 形参是 __time64_t*，必须先取地址 */
    var tv = rt_alloc(8)
    Memory.store(tv, 0, t)
    var tm = _localtime64(tv)
    free(tv)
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

function rt_timer_sleep(ms: int): int {
    Sleep(ms)
    return 0
}

/* ---------------------------------------------------------------- 数学 */

function rt_math_abs(v: int): int {
    if v < 0 {
        return 0 - v
    }
    return v
}

function rt_math_min(a: int, b: int): int {
    if a < b {
        return a
    }
    return b
}

function rt_math_max(a: int, b: int): int {
    if a > b {
        return a
    }
    return b
}

function rt_math_floor(v: float): float {
    return floor(v)
}

function rt_math_ceil(v: float): float {
    return ceil(v)
}

function rt_math_round(v: float): float {
    return floor(v + 0.5)
}

function rt_math_sqrt(v: float): float {
    return sqrt(v)
}

function rt_math_pow(a: float, b: float): float {
    return pow(a, b)
}

function rt_math_sin(v: float): float {
    return sin(v)
}

function rt_math_cos(v: float): float {
    return cos(v)
}

function rt_math_tan(v: float): float {
    return tan(v)
}

function rt_math_log(v: float): float {
    return log(v)
}

function rt_math_log10(v: float): float {
    return log10(v)
}

function rt_math_exp(v: float): float {
    return exp(v)
}

function rt_math_clamp(v: float, lo: float, hi: float): float {
    if v < lo {
        return lo
    }
    if v > hi {
        return hi
    }
    return v
}

function rt_math_random(): float {
    if g_rand_seeded == 0 {
        g_rand_seeded = 1
        srand(time(0))
    }
    return (float)rand() / 2147483647.0
}

/* ---------------------------------------------------------------- 数字 */

function rt_number_parse_int(s: int): int {
    return rt_string_to_int(s)
}

function rt_number_parse_float(s: int): float {
    return rt_string_to_float(s)
}

function rt_number_to_string(v: int): int {
    return rt_string_from_i64(v)
}
