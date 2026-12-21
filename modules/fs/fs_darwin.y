// ============================================================================
// YI 标准库 —— fs/fs_darwin
//
// 原始文件操作（macOS）。darwin 平台层尚未接入时本文件不参与编译；实现与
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
extern function remove(path: int): int
extern function rename(src: int, dst: int): int
extern function mkdir(path: int, mode: int): int

export function fs_open(path: string, mode: string): int {
    return fopen(path.cstr(), mode.cstr())
}

export function fs_close(h: int): int {
    if h == 0 {
        return -1
    }
    return fclose(h)
}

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

export function fs_write(h: int, buf: int, n: int): int {
    if h == 0 || n <= 0 {
        return -1
    }
    return fwrite(buf, 1, n, h)
}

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

/* 目录遍历：darwin 需要 opendir/readdir（平台层接入时补上） */
export function fs_list(path: string): string {
    return ""
}

export function fs_mkdir(path: string): int {
    if mkdir(path.cstr(), 493) == 0 {
        return 1
    }
    return 0
}
