// ============================================================================
// YI 标准库 —— fs/fs_none
//
// 裸机（noabi）：没有文件系统，全部返回"不支持"。
//   fs_open/fs_close            → -1
//   fs_read/fs_write/fs_seek   → -1
//   fs_exists/fs_remove/...     → 0
//   fs_size                      → -1
//   fs_list                      → ""
// ============================================================================

export function fs_open(path: string, mode: string): int {
    return -1
}

export function fs_close(h: int): int {
    return -1
}

export function fs_read(h: int, buf: int, n: int): int {
    return -1
}

export function fs_write(h: int, buf: int, n: int): int {
    return -1
}

export function fs_seek(h: int, off: int, whence: int): int {
    return -1
}

export function fs_flush(h: int): int {
    return -1
}

export function fs_exists(path: string): int {
    return 0
}

export function fs_remove(path: string): int {
    return 0
}

export function fs_rename(src: string, dst: string): int {
    return 0
}

export function fs_size(path: string): int {
    return -1
}

export function fs_list(path: string): string {
    return ""
}

export function fs_mkdir(path: string): int {
    return 0
}
