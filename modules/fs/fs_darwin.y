// ============================================================================
// YI 标准库 —— fs/fs_darwin
//
// 文件系统平台实现（macOS）。darwin 平台层尚未接入时本文件不参与编译；实现与
// fs_windows.y 相同的 C 库路径（libc 的 fopen/fread/FindFirstFile 等价物）。
// 说明：目录遍历在 macOS 上应为 opendir/readdir，这里先按 POSIX 结构预留。
// ============================================================================

extern function fopen(path: int, mode: int): int
extern function fclose(fp: int): int
extern function fread(buf: int, sz: int, n: int, fp: int): int
extern function fwrite(buf: int, sz: int, n: int, fp: int): int
extern function fseek(fp: int, off: int, whence: int): int
extern function ftell(fp: int): int
extern function fflush(fp: int): int
extern function c_remove(path: int): int      /* libc remove，c_ 前缀避开同名 YI 函数 */
extern function c_rename(src: int, dst: int): int
extern function c_mkdir(path: int, mode: int): int

export function open(path: string, mode: string): int {
    return fopen(path.cstr(), mode.cstr())
}

export function close(h: int): int {
    if h == 0 {
        return -1
    }
    return fclose(h)
}

export function read(h: int, buf: int, n: int): int {
    if h == 0 || n <= 0 {
        return -1
    }
    var got = fread(buf, 1, n, h)
    if got < 0 {
        return -1
    }
    return got
}

export function write(h: int, buf: int, n: int): int {
    if h == 0 || n <= 0 {
        return -1
    }
    return fwrite(buf, 1, n, h)
}

export function seek(h: int, off: int, whence: int): int {
    if h == 0 {
        return -1
    }
    if fseek(h, off, whence) != 0 {
        return -1
    }
    return ftell(h)
}

export function flush(h: int): int {
    if h == 0 {
        return -1
    }
    return fflush(h)
}

export function exists(path: string): bool {
    var fp = fopen(path.cstr(), "rb".cstr())
    if fp == 0 {
        return false
    }
    fclose(fp)
    return true
}

export function remove(path: string): int {
    if c_remove(path.cstr()) == 0 {
        return 1
    }
    return 0
}

export function rename(src: string, dst: string): int {
    if c_rename(src.cstr(), dst.cstr()) == 0 {
        return 1
    }
    return 0
}

export function size(path: string): int {
    var fp = fopen(path.cstr(), "rb".cstr())
    if fp == 0 {
        return -1
    }
    fseek(fp, 0, 2)
    var n = ftell(fp)
    fclose(fp)
    return n
}

/* 目录遍历：darwin 需要 opendir/readdir（平台层接入时补上） */
export function list(path: string): string {
    return ""
}

export function mkdir(path: string): int {
    if c_mkdir(path.cstr(), 493) == 0 {
        return 1
    }
    if exists(path) {
        return 1
    }
    return 0
}
