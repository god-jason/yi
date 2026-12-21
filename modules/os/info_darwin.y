// ============================================================================
// YI 标准库 —— os/info 的 macOS 实现
// 目标为 darwin 时自动参与编译（Go 风格后缀）。
// ============================================================================

export function platform(): string {
    return "darwin"
}

export function arch(): string {
    return "arm64"
}

export function temp_dir(): string {
    return "/tmp"
}

export function home_dir(): string {
    return getenv("HOME")
}
