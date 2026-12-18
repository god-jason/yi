// ============================================================================
// YI 标准库 —— fs/path 的 macOS 实现
// 目标为 darwin 时自动参与编译（Go 风格后缀）。
// ============================================================================

function path_sep(): string {
    return "/"
}

function path_isAbs(p: string): bool {
    if p.length == 0 {
        return false
    }
    return p.charCodeAt(0) == 47
}

function path_home(): string {
    return os.getenv("HOME")
}

function path_normalize(p: string): string {
    return p
}
