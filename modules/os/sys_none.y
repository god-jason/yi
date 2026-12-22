// ============================================================================
// YI 标准库 —— os/sys（裸机 / noabi）
//
// 没有系统调用：进程、时间、随机数都是"不支持"或本地实现。
//   exec → -1，cwd → ""，pid → 0，now → 0，sleep → 空操作
//   随机数是纯 YI 实现；localtime 仍可算出 1970-01-01
// ============================================================================

export function envp(): int {
    return 0
}

export function exec(cmd: string): int {
    return -1
}

export function cwd(): string {
    return ""
}

export function pid(): int {
    return 0
}

export function sleep(ms: int): void {
}

/* ---------------------------------------------------------------- 时间 */

/* 裸机没有 RTC 访问，固定返回 0（1970-01-01 00:00:00 UTC） */
export function now(): int {
    return 0
}

/* civil_from_days：天数 → (年, 月, 日)，Howard Hinnant 算法 */
export function days_from_civil(y: int, m: int, d: int): int {
    var yy = y
    if m <= 2 {
        yy -= 1
    }
    var era = yy / 400
    if yy < 0 && yy % 400 != 0 {
        era -= 1
    }
    var yoe = yy - era * 400
    var mp = m - 3
    if m <= 2 {
        mp = m + 9
    }
    var doy = (153 * mp + 2) / 5 + d - 1
    var doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146097 + doe - 719468
}

/* 填充与 struct tm 相同布局的 40 字节结构（只填用到的字段） */
export function localtime(t: int): int {
    var tm = rt_alloc(48)
    var i = 0
    while i < 48 {
        *((Ptr<byte>)((int)tm + i)) = 0
        i += 1
    }
    var days = t / 86400
    var rem = t - days * 86400
    if rem < 0 {
        rem = rem + 86400
        days = days - 1
    }
    *((Ptr<int>)((int)tm + 0)) = rem - (rem / 60) * 60
    *((Ptr<int>)((int)tm + 4)) = (rem / 60) - (rem / 3600) * 60
    *((Ptr<int>)((int)tm + 8)) = rem / 3600
    /* days → 年月日 */
    var z = days + 719468
    var era = z / 146097
    var doe = z - era * 146097
    var yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
    var y = yoe + era * 400
    var doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
    var mp = (5 * doy + 2) / 153
    var d = doy - (153 * mp + 2) / 5 + 1
    var m = mp - 9
    if mp < 10 {
        m = mp + 3
    }
    if m <= 2 {
        y = y + 1
    }
    *((Ptr<int>)((int)tm + 12)) = d
    *((Ptr<int>)((int)tm + 16)) = m - 1
    *((Ptr<int>)((int)tm + 20)) = y - 1900
    var w = (days + 4) - ((days + 4) / 7) * 7
    if w < 0 {
        w = w + 7
    }
    *((Ptr<int>)((int)tm + 24)) = w
    *((Ptr<int>)((int)tm + 28)) = days - days_from_civil(y, 1, 1)
    return tm
}

/* ---------------------------------------------------------------- 随机数 */

export var g_rand_state: int = 1

export function rand_seed(s: int): void {
    g_rand_state = (s * 6364136223846793005 + 1442695040888963407) | 1
}

export function rand_next(): int {
    g_rand_state = g_rand_state * 6364136223846793005 + 1442695040888963407
    return (g_rand_state >> 33) & 2147483647
}
