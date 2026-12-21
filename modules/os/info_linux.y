// ============================================================================
// YI 标准库 —— os/info 的 Linux 实现
// 目标为 linux 时自动参与编译（Go 风格后缀）。
// ============================================================================

export function platform(): string {
    return "linux"
}

export function arch(): string {
    return "x64"
}

export function temp_dir(): string {
    return "/tmp"
}

export function home_dir(): string {
    return getenv("HOME")
}
