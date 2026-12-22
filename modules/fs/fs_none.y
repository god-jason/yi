// ============================================================================
// YI 标准库 —— fs/fs_none
//
// 裸机（noabi）：没有文件系统，全部返回"不支持"。
//   open/close            → -1
//   read/write/seek       → -1
//   exists/remove/...     → 0
//   size                  → -1
//   list                  → ""
// ============================================================================

export function open(path: string, mode: string): int {
    return -1
}

export function close(h: int): int {
    return -1
}

export function read(h: int, buf: int, n: int): int {
    return -1
}

export function write(h: int, buf: int, n: int): int {
    return -1
}

export function seek(h: int, off: int, whence: int): int {
    return -1
}

export function flush(h: int): int {
    return -1
}

export function exists(path: string): bool {
    return false
}

export function remove(path: string): int {
    return 0
}

export function rename(src: string, dst: string): int {
    return 0
}

export function size(path: string): int {
    return -1
}

export function list(path: string): string {
    return ""
}

export function mkdir(path: string): int {
    return 0
}
