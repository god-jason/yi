// ============================================================================
// YI 运行时 —— 系统实现（Linux / 原始系统调用）
//
// 不链接 libc：文件、进程、时间、随机数全部走 Sys.call；
// 数学函数（floor/ceil/sqrt/exp/log/pow/sin/cos/tan）用 YI 自己实现，
// 因此 linux-x64 静态可执行文件没有任何动态依赖。
// ============================================================================

/* x86-64 系统调用号 */
/* 0 read  1 write  2 open  3 close  8 lseek  35 nanosleep  39 getpid
   57 fork  59 execve  61 wait4  79 getcwd  83 mkdir  87 unlink
   228 clock_gettime  231 exit_group */

/* 堆（供 rt_args 等内部小对象使用；正式分配在 rt_plat_linux.y） */

export function rt_os_open(path: int, flags: int, mode: int): int {
    return Sys.call(2, rt_cstr(path), flags, mode, 0, 0, 0)
}

export function rt_os_close(fd: int): int {
    return Sys.call(3, fd, 0, 0, 0, 0, 0)
}

export function rt_os_read(fd: int, buf: int, n: int): int {
    return Sys.call(0, fd, buf, n, 0, 0, 0)
}

export function rt_os_write(fd: int, buf: int, n: int): int {
    return Sys.call(1, fd, buf, n, 0, 0, 0)
}

export function rt_os_lseek(fd: int, off: int, whence: int): int {
    return Sys.call(8, fd, off, whence, 0, 0, 0)
}

/* ---------------------------------------------------------------- 文件 */

export function rt_file_exists(path: int): int {
    var fd = rt_os_open(path, 0, 0)
    if fd < 0 {
        return 0
    }
    rt_os_close(fd)
    return 1
}

export function rt_file_read_all_path(path: int): int {
    var fd = rt_os_open(path, 0, 0)
    if fd < 0 {
        return ""
    }
    var n = rt_os_lseek(fd, 0, 2)
    rt_os_lseek(fd, 0, 0)
    if n < 0 {
        n = 0
    }
    var buf = rt_alloc(n + 1)
    var got = 0
    while got < n {
        var k = rt_os_read(fd, buf + got, n - got)
        if k <= 0 {
            break
        }
        got = got + k
    }
    rt_os_close(fd)
    Memory.store8(buf, got, 0)
    return rt_str_from_cstr(buf, got)
}

export function rt_file_write_text(path: int, text: int): void {
    /* O_WRONLY|O_CREAT|O_TRUNC = 1|64|512 */
    var fd = rt_os_open(path, 577, 420)
    if fd < 0 {
        return
    }
    var n = rt_string_len(text)
    var done = 0
    while done < n {
        var k = rt_os_write(fd, Memory.load(text, 48) + done, n - done)
        if k <= 0 {
            break
        }
        done = done + k
    }
    rt_os_close(fd)
}

export function rt_file_append_text(path: int, text: int): void {
    /* O_WRONLY|O_CREAT|O_APPEND = 1|64|1024 */
    var fd = rt_os_open(path, 1089, 420)
    if fd < 0 {
        return
    }
    var n = rt_string_len(text)
    var done = 0
    while done < n {
        var k = rt_os_write(fd, Memory.load(text, 48) + done, n - done)
        if k <= 0 {
            break
        }
        done = done + k
    }
    rt_os_close(fd)
}

export function rt_file_remove(path: int): int {
    if Sys.call(87, rt_cstr(path), 0, 0, 0, 0, 0) == 0 {
        return 1
    }
    return 0
}

/* 列目录：返回以 "\n" 分隔的文件名（跳过 "." 与 ".."）；目录不可读返回 ""
 * getdents64（217）：linux_dirent64 的 d_reclen 在偏移 16，d_name 在偏移 19。 */
export function rt_file_list(path: int): int {
    var fd = rt_os_open(path, 65536, 0)          /* O_RDONLY | O_DIRECTORY */
    if fd < 0 {
        return ""
    }
    var out = new Buffer()
    var buf = rt_alloc(4096)
    var first = 1
    var more = 1
    while more != 0 {
        var n = Sys.call(217, fd, buf, 4096, 0, 0, 0)
        if n <= 0 {
            more = 0
        } else {
            var off = 0
            while off < n {
                var reclen = (Memory.load8(buf, off + 16) & 255) +
                             ((Memory.load8(buf, off + 17) & 255) << 8)
                var np = buf + off + 19
                var nl = 0
                while Memory.load8(np, nl) != 0 {
                    nl += 1
                }
                var dotOne = nl == 1 && Memory.load8(np, 0) == 46
                var dotTwo = nl == 2 && Memory.load8(np, 0) == 46 && Memory.load8(np, 1) == 46
                if nl > 0 && !dotOne && !dotTwo {
                    if first == 0 {
                        out.writeUint8(10)
                    }
                    var k = 0
                    while k < nl {
                        out.writeUint8(Memory.load8(np, k))
                        k += 1
                    }
                    first = 0
                }
                off += reclen
            }
        }
    }
    rt_os_close(fd)
    return out.text()
}

export function rt_file_size(path: int): int {
    var fd = rt_os_open(path, 0, 0)
    if fd < 0 {
        return -1
    }
    var n = rt_os_lseek(fd, 0, 2)
    rt_os_close(fd)
    return n
}

export function rt_file_read_bytes(path: int): int {
    var b = new Buffer()
    var fd = rt_os_open(path, 0, 0)
    if fd < 0 {
        return b
    }
    var n = rt_os_lseek(fd, 0, 2)
    rt_os_lseek(fd, 0, 0)
    if n < 0 {
        n = 0
    }
    b.reserve(n + 1)
    var got = 0
    while got < n {
        var k = rt_os_read(fd, b.data + got, n - got)
        if k <= 0 {
            break
        }
        got = got + k
    }
    rt_os_close(fd)
    b.len = got
    return b
}

export function rt_file_write_bytes(path: int, buf: int): void {
    var fd = rt_os_open(path, 577, 420)
    if fd < 0 {
        return
    }
    var n = Memory.load(buf, RtOff.Len)
    var done = 0
    while done < n {
        var k = rt_os_write(fd, Memory.load(buf, RtOff.Data) + done, n - done)
        if k <= 0 {
            break
        }
        done = done + k
    }
    rt_os_close(fd)
}

export function rt_file_append_bytes(path: int, buf: int): void {
    var fd = rt_os_open(path, 1089, 420)
    if fd < 0 {
        return
    }
    var n = Memory.load(buf, RtOff.Len)
    var done = 0
    while done < n {
        var k = rt_os_write(fd, Memory.load(buf, RtOff.Data) + done, n - done)
        if k <= 0 {
            break
        }
        done = done + k
    }
    rt_os_close(fd)
}

/* ---------------------------------------------------------------- 进程 */

/* 环境变量表：入口桩给的 argv 之后就是 envp */
export function rt_envp(): int {
    return g_argv + (g_argc + 1) * 8
}

export function rt_os_getenv(name: int): int {
    var p = rt_envp()
    var want = rt_cstr(name)
    var wl = rt_strlen(want)
    var i = 0
    while 1 == 1 {
        var e = Memory.load(p, i * 8)
        if e == 0 {
            return ""
        }
        var j = 0
        while j < wl {
            if Memory.load8(e, j) != Memory.load8(want, j) {
                break
            }
            j += 1
        }
        if j == wl && Memory.load8(e, j) == 61 {
            return rt_string_new_static(e + wl + 1)
        }
        i += 1
    }
    return ""
}

export function rt_os_getcwd(): int {
    var buf = rt_alloc(1024)
    if Sys.call(79, buf, 1024, 0, 0, 0, 0) < 0 {
        return ""
    }
    return rt_string_new_static(buf)
}

export function rt_os_getpid(): int {
    return rt_plat_getpid()
}

export function rt_os_exit(code: int): void {
    rt_plat_exit(code)
}

/* system(cmd)：fork + execve(/bin/sh -c cmd) + wait4 */
export function rt_os_run(cmd: int): int {
    var argv = rt_alloc(32)
    Memory.store(argv, 0, rt_cstr("/bin/sh"))
    Memory.store(argv, 8, rt_cstr("-c"))
    Memory.store(argv, 16, rt_cstr(cmd))
    Memory.store(argv, 24, 0)
    var pid = Sys.call(57, 0, 0, 0, 0, 0, 0)
    if pid == 0 {
        Sys.call(59, rt_cstr("/bin/sh"), argv, rt_envp(), 0, 0, 0)
        rt_plat_exit(127)
    }
    if pid < 0 {
        return -1
    }
    var status = rt_alloc(8)
    Memory.store(status, 0, 0)
    Sys.call(61, pid, status, 0, 0, 0, 0)
    var st = Memory.load(status, 0)
    return (st >> 8) & 255
}

export function rt_os_mkdir(path: int): int {
    if Sys.call(83, rt_cstr(path), 493, 0, 0, 0, 0) == 0 {
        return 1
    }
    return 0
}

export function rt_os_setenv(name: int, value: int): int {
    /* 静态链接进程无法修改环境表，返回失败 */
    return 0
}

/* ---------------------------------------------------------------- 时间 */

export function rt_time_seconds(): int {
    var ts = rt_alloc(16)
    Memory.store(ts, 0, 0)
    Memory.store(ts, 8, 0)
    Sys.call(228, 0, ts, 0, 0, 0, 0)
    return Memory.load(ts, 0)
}

/* civil_from_days：天数 → (年, 月, 日)，Howard Hinnant 算法 */
export function rt_days_from_civil(y: int, m: int, d: int): int {
    var yy = y
    if m <= 2 {
        yy -= 1
    }
    var era = yy / 400
    if yy < 0 && yy % 400 != 0 {
        era -= 1
    }
    var yoe = yy - era * 400
    var mp = m - 3
    if m <= 2 {
        mp = m + 9
    }
    var doy = (153 * mp + 2) / 5 + d - 1
    var doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146097 + doe - 719468
}

/* 填充与 struct tm 相同布局的 40 字节结构（只填用到的字段） */
export function rt_localtime(t: int): int {
    var tm = rt_alloc(48)
    var i = 0
    while i < 48 {
        Memory.store8(tm, i, 0)
        i += 1
    }
    var days = t / 86400
    var rem = t - days * 86400
    if rem < 0 {
        rem = rem + 86400
        days = days - 1
    }
    Memory.store(tm, 0, rem - (rem / 60) * 60)
    Memory.store(tm, 4, (rem / 60) - (rem / 3600) * 60)
    Memory.store(tm, 8, rem / 3600)
    /* days → 年月日 */
    var z = days + 719468
    var era = z / 146097
    var doe = z - era * 146097
    var yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    var y = yoe + era * 400
    var doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    var mp = (5 * doy + 2) / 153
    var d = doy - (153 * mp + 2) / 5 + 1
    var m = mp - 9
    if mp < 10 {
        m = mp + 3
    }
    if m <= 2 {
        y = y + 1
    }
    Memory.store(tm, 12, d)
    Memory.store(tm, 16, m - 1)
    Memory.store(tm, 20, y - 1900)
    var w = (days + 4) - ((days + 4) / 7) * 7
    if w < 0 {
        w = w + 7
    }
    Memory.store(tm, 24, w)
    Memory.store(tm, 28, days - rt_days_from_civil(y, 1, 1))
    return tm
}

/* ---------------------------------------------------------------- 随机数 */

export var g_rand_state: int = 1

export function rt_rand_seed(s: int): void {
    g_rand_state = (s * 6364136223846793005 + 1442695040888963407) | 1
}

export function rt_rand_next(): int {
    g_rand_state = g_rand_state * 6364136223846793005 + 1442695040888963407
    return (g_rand_state >> 33) & 2147483647
}

/* ---------------------------------------------------------------- 数学 */

export function rt_math_floor(v: float): float {
    var f = (float)((int)v)
    if f > v {
        return f - 1.0
    }
    return f
}

export function rt_math_ceil(v: float): float {
    var f = (float)((int)v)
    if f < v {
        return f + 1.0
    }
    return f
}

/* 牛顿迭代开方 */
export function rt_math_sqrt(v: float): float {
    if v <= 0.0 {
        return 0.0
    }
    var x = v
    if x < 1.0 {
        x = 1.0
    }
    var i = 0
    while i < 40 {
        x = 0.5 * (x + v / x)
        i += 1
    }
    return x
}

/* e^x：范围归约到 [-ln2/2, ln2/2] 后泰勒展开 */
export function rt_math_exp(v: float): float {
    if v > 700.0 {
        return 1.0e308
    }
    if v < -700.0 {
        return 0.0
    }
    var x = v
    var k = 0
    while x > 0.34657359027997264 {
        x = x - 0.6931471805599453
        k += 1
    }
    while x < -0.34657359027997264 {
        x = x + 0.6931471805599453
        k -= 1
    }
    var term = 1.0
    var sum = 1.0
    var n = 1
    while n <= 20 {
        term = term * x / (float)n
        sum = sum + term
        n += 1
    }
    while k > 0 {
        sum = sum * 2.0
        k -= 1
    }
    while k < 0 {
        sum = sum * 0.5
        k += 1
    }
    return sum
}

/* ln(x)：把 x 归约到 [1,2)，用 atanh 级数 */
export function rt_math_log(v: float): float {
    if v <= 0.0 {
        return 0.0
    }
    var x = v
    var k = 0
    while x >= 2.0 {
        x = x * 0.5
        k += 1
    }
    while x < 1.0 {
        x = x * 2.0
        k -= 1
    }
    var y = (x - 1.0) / (x + 1.0)
    var y2 = y * y
    var term = y
    var sum = y
    var n = 3
    while n < 40 {
        term = term * y2
        sum = sum + term / (float)n
        n += 2
    }
    return 2.0 * sum + (float)k * 0.6931471805599453
}

export function rt_math_log10(v: float): float {
    return rt_math_log(v) * 0.4342944819032518
}

export function rt_math_pow(a: float, b: float): float {
    if b == 0.0 {
        return 1.0
    }
    if a == 0.0 {
        return 0.0
    }
    if a > 0.0 {
        return rt_math_exp(b * rt_math_log(a))
    }
    /* 负底数：只支持整数指数 */
    var n = (int)b
    var r = 1.0
    var cnt = n
    if cnt < 0 {
        cnt = 0 - cnt
    }
    var i = 0
    while i < cnt {
        r = r * a
        i += 1
    }
    if n < 0 {
        return 1.0 / r
    }
    return r
}

export function rt_math_sin(v: float): float {
    var x = v
    var k = (int)(x / 6.283185307179586)
    x = x - (float)k * 6.283185307179586
    var t = x
    var s = x
    var n = 1
    while n <= 12 {
        t = 0.0 - t * x * x / (float)((2 * n) * (2 * n + 1))
        s = s + t
        n += 1
    }
    return s
}

export function rt_math_cos(v: float): float {
    var x = v
    var k = (int)(x / 6.283185307179586)
    x = x - (float)k * 6.283185307179586
    var t = 1.0
    var s = 1.0
    var n = 1
    while n <= 12 {
        t = 0.0 - t * x * x / (float)((2 * n - 1) * (2 * n))
        s = s + t
        n += 1
    }
    return s
}

export function rt_math_tan(v: float): float {
    var c = rt_math_cos(v)
    if c == 0.0 {
        return 0.0
    }
    return rt_math_sin(v) / c
}

/* ------------------------------------------------- 文件流（句柄式 IO）
 * 句柄是内核 fd（< 0 表示无效）。模式串按首字符与是否含 '+' 映射 open flags。 */
export function rt_file_mode_flags(mode: int): int {
    var n = rt_string_len(mode)
    var d = Memory.load(mode, 48)
    var c = 0
    if n > 0 {
        c = Memory.load8(d, 0)
    }
    var plus = 0
    var i = 0
    while i < n {
        if Memory.load8(d, i) == 43 {
            plus = 1
        }
        i += 1
    }
    if c == 119 {
        /* 'w'：O_RDWR/O_WRONLY | O_CREAT | O_TRUNC */
        if plus == 1 {
            return 578
        }
        return 577
    }
    if c == 97 {
        /* 'a'：O_RDWR/O_WRONLY | O_CREAT | O_APPEND */
        if plus == 1 {
            return 1090
        }
        return 1089
    }
    if plus == 1 {
        return 2
    }
    return 0
}

export function rt_file_open(path: int, mode: int): int {
    return rt_os_open(path, rt_file_mode_flags(mode), 420)
}

export function rt_file_close(h: int): int {
    if h < 0 {
        return -1
    }
    return rt_os_close(h)
}

export function rt_file_read(h: int, buf: int, n: int): int {
    if h < 0 || n <= 0 {
        return -1
    }
    var got = rt_os_read(h, Memory.load(buf, RtOff.Data), n)
    if got < 0 {
        return -1
    }
    Memory.store(buf, RtOff.Len, got)
    return got
}

/* 读入固定长度的数组：只写数据区，不修改数组长度（原生数组长度不可变） */
export function rt_file_read_into(h: int, buf: int, n: int): int {
    if h < 0 || n <= 0 {
        return -1
    }
    return rt_os_read(h, Memory.load(buf, RtOff.Data), n)
}

export function rt_file_write(h: int, buf: int): int {
    if h < 0 {
        return -1
    }
    var n = Memory.load(buf, RtOff.Len)
    if n <= 0 {
        return 0
    }
    var data = Memory.load(buf, RtOff.Data)
    var done = 0
    while done < n {
        var k = rt_os_write(h, data + done, n - done)
        if k <= 0 {
            break
        }
        done += k
    }
    return done
}

export function rt_file_seek(h: int, off: int, whence: int): int {
    if h < 0 {
        return -1
    }
    return rt_os_lseek(h, off, whence)
}

export function rt_file_flush(h: int): int {
    return 0
}
