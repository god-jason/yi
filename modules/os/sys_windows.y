// ============================================================================
// YI 标准库 —— os/sys（Windows / msvcrt + kernel32）
//
// 进程、时间与随机数：
//   exec(cmd)      执行命令并返回退出码（msvcrt system）
//   cwd()          当前工作目录
//   pid()          进程号
//   now()          当前时间戳（秒）
//   rand_seed/rand_next   随机数（msvcrt rand）
//   sleep(ms)      睡眠
//   localtime(t)   struct tm 指针（_localtime64）
// ============================================================================

extern function system(cmd: int): int
extern function _getcwd(buf: int, n: int): int
extern function GetCurrentProcessId(): int
extern function time(t: int): int
extern function _localtime64(t: int): int
extern function rand(): int
extern function srand(seed: int): void
extern function Sleep(ms: int): void

/* ---------------------------------------------------------------- 进程 */

export function exec(cmd: string): int {
    return system(cmd.cstr())
}

export function cwd(): string {
    var buf = rt_alloc(1024)
    if _getcwd(buf, 1024) == 0 {
        return ""
    }
    return String.fromCString(buf)
}

export function pid(): int {
    return GetCurrentProcessId()
}

export function sleep(ms: int): void {
    Sleep(ms)
}

/* ---------------------------------------------------------------- 时间 */

export function now(): int {
    return time(0)
}

/* struct tm 指针（msvcrt 的 _localtime64 形参是 __time64_t*） */
export function localtime(t: int): int {
    var tv = rt_alloc(8)
    *((Ptr<int>)((int)tv + 0)) = t
    var tm = _localtime64(tv)
    rt_free(tv)
    return tm
}

/* ---------------------------------------------------------------- 随机数 */

export function rand_seed(s: int): void {
    srand(s)
}

export function rand_next(): int {
    return rand()
}
