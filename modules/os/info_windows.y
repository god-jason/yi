// ============================================================================
// YI 标准库 —— os/info 的 Windows 实现
// 目标为 windows 时自动参与编译（Go 风格后缀）。
// ============================================================================

export function platform(): string {
    return "windows"
}

export function arch(): string {
    var pa = getenv("PROCESSOR_ARCHITECTURE")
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

export function temp_dir(): string {
    var t = getenv("TEMP")
    if t.length == 0 {
        t = getenv("TMP")
    }
    return t
}

export function home_dir(): string {
    return getenv("USERPROFILE")
}
