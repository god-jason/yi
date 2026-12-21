// ============================================================================
// YI 标准库 —— os/env
//
// 进程与运行环境（平台无关，底层是运行时的 rt_os_* / rt_timer_sleep）：
//   argc / argv           命令行
//   getenv / setenv       环境变量
//   getcwd                当前工作目录
//   getpid                进程号
//   exit / exec           退出 / 执行命令
//   mkdir                 创建目录
//   sleep                 睡眠毫秒
//
// 名字不带包名前缀：直接 argc() / getenv("PATH") / sleep(100) 使用。
// ============================================================================

/* 命令行参数个数（含程序名） */
export function argc(): int {
    return rt_os_argc()
}

/* 第 i 个命令行参数（越界返回空串） */
export function argv(i: int): string {
    if i < 0 {
        return ""
    }
    return rt_os_argv(i)
}

/* 读环境变量（不存在返回空串） */
export function getenv(name: string): string {
    return rt_os_getenv(name)
}

/* 写环境变量，成功返回 true */
export function setenv(name: string, value: string): bool {
    return rt_os_setenv(name, value) != 0
}

/* 当前工作目录 */
export function getcwd(): string {
    return rt_os_getcwd()
}

/* 进程号 */
export function getpid(): int {
    return rt_os_getpid()
}

/* 退出进程 */
export function exit(code: int): void {
    rt_os_exit(code)
}

/* 执行命令并返回退出码 */
export function exec(cmd: string): int {
    return rt_os_run(cmd)
}

/* 创建目录（不递归，已存在也算成功） */
export function mkdir(path: string): bool {
    return rt_os_mkdir(path) != 0
}

/* 睡眠毫秒（原 Timer.sleep） */
export function sleep(ms: int): void {
    rt_timer_sleep(ms)
}
