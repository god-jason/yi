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
extern function getenv(name: int): int
/* 目录遍历（rt_file_list）：kernel32 的 FindFirstFileA/FindNextFileA/FindClose */
extern function FindFirstFileA(pattern: int, data: int): int
extern function FindNextFileA(handle: int, data: int): int
extern function FindClose(handle: int): int

/* ---------------------------------------------------------------- 文件 */

export function rt_file_exists(path: int): int {
    var fp = fopen(rt_cstr(path), rt_cstr("rb"))
    if fp == 0 {
        return 0
    }
    fclose(fp)
    return 1
}

export function rt_file_read_all_path(path: int): string {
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
    rt_mem_store8(buf, got, 0)
    return String.fromCStringN(buf, got)
}

export function rt_file_write_text(path: int, text: int): void {
    var fp = fopen(rt_cstr(path), rt_cstr("wb"))
    if fp == 0 {
        return
    }
    var textStr = rt_mem_as_string(text)
    var n = textStr.length
    if n > 0 {
        fwrite(rt_mem_load(text, 48), 1, n, fp)
    }
    fclose(fp)
}

export function rt_file_append_text(path: int, text: int): void {
    var fp = fopen(rt_cstr(path), rt_cstr("ab"))
    if fp == 0 {
        return
    }
    var textStr = rt_mem_as_string(text)
    var n = textStr.length
    if n > 0 {
        fwrite(rt_mem_load(text, 48), 1, n, fp)
    }
    fclose(fp)
}

export function rt_file_remove(path: int): int {
    if remove(rt_cstr(path)) == 0 {
        return 1
    }
    return 0
}

/* 列目录：返回以 "\n" 分隔的文件名（跳过 "." 与 ".."）；目录不可读返回 ""
 * WIN32_FIND_DATAA 的 cFileName 在偏移 44，缓冲按 352 字节分配。 */
export function rt_file_list(path: int): string {
    var p = rt_cstr(path)
    var n = rt_strlen(p)
    var pat = rt_alloc(n + 3)
    rt_memcpy(pat, p, n)
    rt_mem_store8(pat, n, 92)          /* '\\' */
    rt_mem_store8(pat, n + 1, 42)      /* '*' */
    rt_mem_store8(pat, n + 2, 0)
    var data = rt_alloc(352)
    rt_memset(data, 0, 352)
    var h = FindFirstFileA(pat, data)
    if h == -1 {
        return ""
    }
    var out = new Buffer()
    var first = 1
    var more = 1
    while more != 0 {
        var np = data + 44
        var nl = rt_strlen(np)
        var dotOne = nl == 1 && rt_mem_load8(np, 0) == 46
        var dotTwo = nl == 2 && rt_mem_load8(np, 0) == 46 && rt_mem_load8(np, 1) == 46
        if nl > 0 && !dotOne && !dotTwo {
            if first == 0 {
                out.writeUint8(10)
            }
            var k = 0
            while k < nl {
                out.writeUint8(rt_mem_load8(np, k))
                k += 1
            }
            first = 0
        }
        if FindNextFileA(h, data) == 0 {
            more = 0
        }
    }
    FindClose(h)
    return out.text()
}

export function rt_file_size(path: int): int {
    var fp = fopen(rt_cstr(path), rt_cstr("rb"))
    if fp == 0 {
        return -1
    }
    fseek(fp, 0, 2)
    var n = ftell(fp)
    fclose(fp)
    return n
}

export function rt_file_read_bytes(path: int): Buffer {
    var b = new Buffer()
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
    b.reserve(n + 1)
    var got = 0
    if n > 0 {
        got = fread(b.data, 1, n, fp)
    }
    fclose(fp)
    b.len = got
    return b
}

export function rt_file_write_bytes(path: int, buf: int): void {
    var fp = fopen(rt_cstr(path), rt_cstr("wb"))
    if fp == 0 {
        return
    }
    var n = rt_mem_load(buf, RtOff.Len)
    if n > 0 {
        fwrite(rt_mem_load(buf, RtOff.Data), 1, n, fp)
    }
    fclose(fp)
}

export function rt_file_append_bytes(path: int, buf: int): void {
    var fp = fopen(rt_cstr(path), rt_cstr("ab"))
    if fp == 0 {
        return
    }
    var n = rt_mem_load(buf, RtOff.Len)
    if n > 0 {
        fwrite(rt_mem_load(buf, RtOff.Data), 1, n, fp)
    }
    fclose(fp)
}

/* ---------------------------------------------------------------- 进程 */

export function rt_os_getenv(name: int): string {
    var p = getenv(rt_cstr(name))
    if p == 0 {
        return ""
    }
    return String.fromCString(p)
}

export function rt_os_getcwd(): string {
    var buf = rt_alloc(1024)
    if _getcwd(buf, 1024) == 0 {
        return ""
    }
    return String.fromCString(buf)
}

export function rt_os_getpid(): int {
    return rt_plat_getpid()
}

export function rt_os_exit(code: int): void {
    rt_plat_exit(code)
}

export function rt_os_run(cmd: int): int {
    return system(rt_cstr(cmd))
}

export function rt_os_mkdir(path: int): int {
    if _mkdir(rt_cstr(path)) == 0 {
        return 1
    }
    return 0
}

export function rt_os_setenv(name: int, value: int): int {
    if _putenv_s(rt_cstr(name), rt_cstr(value)) == 0 {
        return 1
    }
    return 0
}

/* ---------------------------------------------------------------- 时间 */

export function rt_time_seconds(): int {
    return time(0)
}

/* struct tm 指针（msvcrt 的 _localtime64 形参是 __time64_t*） */
export function rt_localtime(t: int): int {
    var tv = rt_alloc(8)
    rt_mem_store(tv, 0, t)
    var tm = _localtime64(tv)
    rt_free(tv)
    return tm
}

/* ---------------------------------------------------------------- 随机数 */

export function rt_rand_seed(s: int): void {
    srand(s)
}

export function rt_rand_next(): int {
    return rand()
}

/* ------------------------------------------------- 文件流（句柄式 IO）
 * 句柄就是 msvcrt 的 FILE*（0 表示无效）。读/写都以 Buffer 为载体：
 *   rt_file_read(h, buf, n)  读至 buf.data（调用方先 resize 出 n 字节空间），
 *                            返回实际字节数，0 = EOF，< 0 = 错误；
 *                            同时把 Buffer.len 改成实际读到的字节数。
 *   rt_file_write(h, buf)    写出 buf 的前 len 字节，返回写入字节数。 */
extern function fflush(fp: int): int

export function rt_file_open(path: int, mode: int): int {
    return fopen(rt_cstr(path), rt_cstr(mode))
}

export function rt_file_close(h: int): int {
    if h == 0 {
        return -1
    }
    return fclose(h)
}

export function rt_file_read(h: int, buf: int, n: int): int {
    if h == 0 || n <= 0 {
        return -1
    }
    var got = fread(rt_mem_load(buf, RtOff.Data), 1, n, h)
    if got < 0 {
        got = 0
    }
    rt_mem_store(buf, RtOff.Len, got)
    return got
}

/* 读入固定长度的数组：只写数据区，不修改数组长度（原生数组长度不可变） */
export function rt_file_read_into(h: int, buf: int, n: int): int {
    if h == 0 || n <= 0 {
        return -1
    }
    var got = fread(rt_mem_load(buf, RtOff.Data), 1, n, h)
    if got < 0 {
        return -1
    }
    return got
}

export function rt_file_write(h: int, buf: int): int {
    if h == 0 {
        return -1
    }
    var n = rt_mem_load(buf, RtOff.Len)
    if n <= 0 {
        return 0
    }
    return fwrite(rt_mem_load(buf, RtOff.Data), 1, n, h)
}

export function rt_file_seek(h: int, off: int, whence: int): int {
    if h == 0 {
        return -1
    }
    if fseek(h, off, whence) != 0 {
        return -1
    }
    return ftell(h)
}

export function rt_file_flush(h: int): int {
    if h == 0 {
        return -1
    }
    return fflush(h)
}
