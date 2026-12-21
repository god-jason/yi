// ============================================================================
// YI 标准库 —— fs/fs_windows
//
// 原始文件操作（Windows / msvcrt + kernel32），供 fs.y 封装：
//   fs_open/fs_close/fs_read/fs_write/fs_seek/fs_flush
//   fs_exists/fs_remove/fs_rename/fs_size/fs_list/fs_mkdir
// 句柄就是 msvcrt 的 FILE*（0 表示无效）；路径/模式串取 YI 字符串的 data
// 指针（以 0 结尾）。目录遍历用 FindFirstFileA（cFileName 在偏移 44）。
// ============================================================================

extern function fopen(path: int, mode: int): int
extern function fclose(fp: int): int
extern function fread(buf: int, sz: int, n: int, fp: int): int
extern function fwrite(buf: int, sz: int, n: int, fp: int): int
extern function fseek(fp: int, off: int, whence: int): int
extern function ftell(fp: int): int
extern function fflush(fp: int): int
extern function remove(path: int): int
extern function rename(src: int, dst: int): int
extern function _mkdir(path: int): int
extern function FindFirstFileA(pattern: int, data: int): int
extern function FindNextFileA(handle: int, data: int): int
extern function FindClose(handle: int): int

/* 打开：mode 形如 "rb" / "wb" / "ab" / "r+b"；失败返回 0 */
export function fs_open(path: string, mode: string): int {
    return fopen(path.cstr(), mode.cstr())
}

export function fs_close(h: int): int {
    if h == 0 {
        return -1
    }
    return fclose(h)
}

/* 读至多 n 字节到裸指针 buf；0 = EOF，<0 = 错误 */
export function fs_read(h: int, buf: int, n: int): int {
    if h == 0 || n <= 0 {
        return -1
    }
    var got = fread(buf, 1, n, h)
    if got < 0 {
        return -1
    }
    return got
}

/* 写 n 字节，返回实际写入字节数 */
export function fs_write(h: int, buf: int, n: int): int {
    if h == 0 || n <= 0 {
        return -1
    }
    return fwrite(buf, 1, n, h)
}

/* 定位：返回新的绝对位置；whence 0/1/2 = 起始/当前/末尾 */
export function fs_seek(h: int, off: int, whence: int): int {
    if h == 0 {
        return -1
    }
    if fseek(h, off, whence) != 0 {
        return -1
    }
    return ftell(h)
}

export function fs_flush(h: int): int {
    if h == 0 {
        return -1
    }
    return fflush(h)
}

export function fs_exists(path: string): int {
    var fp = fopen(path.cstr(), "rb".cstr())
    if fp == 0 {
        return 0
    }
    fclose(fp)
    return 1
}

export function fs_remove(path: string): int {
    if remove(path.cstr()) == 0 {
        return 1
    }
    return 0
}

export function fs_rename(src: string, dst: string): int {
    if rename(src.cstr(), dst.cstr()) == 0 {
        return 1
    }
    return 0
}

export function fs_size(path: string): int {
    var fp = fopen(path.cstr(), "rb".cstr())
    if fp == 0 {
        return -1
    }
    fseek(fp, 0, 2)
    var n = ftell(fp)
    fclose(fp)
    return n
}

/* 列目录：返回以 "\n" 分隔的文件名（跳过 "." 与 ".."）；不可读返回 ""
 * WIN32_FIND_DATAA 的 cFileName 在偏移 44，缓冲按 352 字节分配。 */
export function fs_list(path: string): string {
    var p = path.cstr()
    var n = strlen(p)
    var pat = rt_alloc(n + 3)
    memcpy(pat, p, n)
    rt_mem_store8(pat, n, 92)          /* '\\' */
    rt_mem_store8(pat, n + 1, 42)      /* '*' */
    rt_mem_store8(pat, n + 2, 0)
    var data = rt_alloc(352)
    memset(data, 0, 352)
    var h = FindFirstFileA(pat, data)
    if h == -1 {
        return ""
    }
    var out = new Buffer()
    var first = 1
    var more = 1
    while more != 0 {
        var np = data + 44
        var nl = strlen(np)
        var dotOne = nl == 1 && rt_mem_load8(np, 0) == '.'
        var dotTwo = nl == 2 && rt_mem_load8(np, 0) == '.' && rt_mem_load8(np, 1) == '.'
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

/* 创建目录（不递归），成功返回 1 */
export function fs_mkdir(path: string): int {
    if _mkdir(path.cstr()) == 0 {
        return 1
    }
    return 0
}
