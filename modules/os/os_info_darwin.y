// ============================================================================
// YI 标准库 —— os/os_info 的 macOS 实现
// 目标为 darwin 时自动参与编译（Go 风格后缀）。
// ============================================================================

function os_platform(): string {
    return "darwin"
}

function os_arch(): string {
    return "arm64"
}

function os_tempDir(): string {
    return "/tmp"
}

function os_homeDir(): string {
    return os.getenv("HOME")
}
