// ============================================================================
// YI 标准库 —— os/os_info
// 系统信息（平台无关部分）；平台实现位于 os_info_windows.y / os_info_linux.y。
// ============================================================================

export function os_info_platform(): string {
    return os_platform()
}

export function os_info_cwd(): string {
    return os.getcwd()
}

export function os_info_pid(): int {
    return os.getpid()
}

export function os_info_env(name: string, fallback: string): string {
    var v = os.getenv(name)
    if v.length == 0 {
        return fallback
    }
    return v
}

/* 形如 "windows/x64 pid=123 cwd=..." 的一行摘要 */
export function os_info_summary(): string {
    return os_platform() + "/" + os_arch() + " pid=" + (string)os.getpid() +
           " cwd=" + os.getcwd()
}

export function os_info_args(): Vector<string> {
    var out: Vector<string> = []
    var i = 1
    while i < os.argc() {
        out.add(os.argv(i))
        i += 1
    }
    return out
}

export function os_info_argCount(): int {
    return os.argc()
}

export function os_info_argAt(i: int, fallback: string): string {
    if i < 0 || i >= os.argc() {
        return fallback
    }
    return os.argv(i)
}

export function os_info_setEnv(name: string, value: string): bool {
    return os.setenv(name, value)
}

export function os_info_mkdir(path: string): bool {
    return os.mkdir(path)
}

/* 执行命令并返回退出码 */
export function os_info_run(cmd: string): int {
    return os.exec(cmd)
}

export function os_info_exit(code: int): void {
    os.exit(code)
}

