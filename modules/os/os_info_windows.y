// ============================================================================
// YI 标准库 —— os/os_info 的 Windows 实现
// 目标为 windows 时自动参与编译（Go 风格后缀）。
// ============================================================================

export function os_platform(): string {
    return "windows"
}

export function os_arch(): string {
    var pa = os.getenv("PROCESSOR_ARCHITECTURE")
    if pa.length == 0 {
        return "x64"
    }
    if pa == "ARM64" {
        return "arm64"
    }
    if pa == "x86" {
        return "x86"
    }
    return "x64"
}

export function os_tempDir(): string {
    var t = os.getenv("TEMP")
    if t.length == 0 {
        t = os.getenv("TMP")
    }
    return t
}

export function os_homeDir(): string {
    return os.getenv("USERPROFILE")
}
