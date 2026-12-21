// ============================================================================
// YI 标准库 —— fs/path 的 Linux/Unix 实现
// 目标为 linux 时自动参与编译（Go 风格后缀）。
// ============================================================================

/* 路径分隔符（POSIX） */
export const PATH_SEP: string = "/"

export function path_sep(): string {
    return PATH_SEP
}

export function path_is_abs(p: string): bool {
    if p.length == 0 {
        return false
    }
    return p.charCodeAt(0) == '/'
}

export function path_home(): string {
    var h = getenv("HOME")
    return h
}

export function path_normalize(p: string): string {
    return p
}
