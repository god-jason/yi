// ============================================================================
// YI 标准库 —— os/info
//
// 系统信息（平台无关部分）；平台实现位于 info_windows.y / info_linux.y /
// info_darwin.y（提供 platform / arch / temp_dir / home_dir）。
//
//   platform / arch         系统与架构名（平台文件实现）
//   temp_dir / home_dir     临时目录与用户主目录（平台文件实现）
//   pid / cwd               进程号与工作目录
//   summary                 一行摘要
//   args / arg_count / arg_at 命令行参数（不含程序名）
//   env_or                  带默认值的环境变量
// ============================================================================

export function pid(): int {
    return getpid()
}

export function cwd(): string {
    return getcwd()
}

export function env_or(name: string, fallback: string): string {
    var v = getenv(name)
    if v.length == 0 {
        return fallback
    }
    return v
}

/* 形如 "windows/x64 pid=123 cwd=..." 的一行摘要 */
export function summary(): string {
    return platform() + "/" + arch() + " pid=" + (string)pid() + " cwd=" + cwd()
}

/* 命令行参数（不含程序名） */
export function args(): Vector<string> {
    var out: Vector<string> = []
    var i = 1
    while i < argc() {
        out.add(argv(i))
        i += 1
    }
    return out
}

export function arg_count(): int {
    return argc()
}

export function arg_at(i: int, fallback: string): string {
    if i < 0 || i >= argc() {
        return fallback
    }
    return argv(i)
}
