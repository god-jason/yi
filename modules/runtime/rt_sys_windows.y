// ============================================================================
// YI 运行时 —— 系统实现（Windows / msvcrt + kernel32）
//
// 文件、进程、时间、随机数与数学都转发到 msvcrt 的真实导出；
// 由自研链接器按 DLL 导入解析（不需要导入库对象）。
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
    return rt_plat_getpid()
}

function rt_os_exit(code: int): void {
    rt_plat_exit(code)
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

function rt_time_seconds(): int {
    return time(0)
}

/* struct tm 指针（msvcrt 的 _localtime64 形参是 __time64_t*） */
function rt_localtime(t: int): int {
    var tv = rt_alloc(8)
    Memory.store(tv, 0, t)
    var tm = _localtime64(tv)
    rt_plat_free(tv)
    return tm
}

/* ---------------------------------------------------------------- 随机数 */

function rt_rand_seed(s: int): void {
    srand(s)
}

function rt_rand_next(): int {
    return rand()
}

/* ---------------------------------------------------------------- 数学 */

function rt_math_floor(v: float): float {
    return floor(v)
}

function rt_math_ceil(v: float): float {
    return ceil(v)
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
