// ============================================================================
// YI 标准库 —— os/os_info 的 Linux 实现
// 目标为 linux 时自动参与编译（Go 风格后缀）。
// ============================================================================

export function os_platform(): string {
    return "linux"
}

export function os_arch(): string {
    return "x64"
}

export function os_tempDir(): string {
    return "/tmp"
}

export function os_homeDir(): string {
    return os.getenv("HOME")
}
