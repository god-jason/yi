// ============================================================================
// YI 标准库 —— time/time_ext
// 时间工具（平台无关），包装内建 Date / Timer。
// ============================================================================

export function time_nowMs(): int {
    return Date.now()
}

export function time_elapsedMs(startMs: int): int {
    return Date.now() - startMs
}

/* 按格式输出当前时间，fmt 形如 "%Y-%m-%d %H:%M:%S"（由运行时实现） */
export function time_formatNow(fmt: string): string {
    return Date.format(Date.now(), fmt)
}

export function time_formatMs(ms: int, fmt: string): string {
    return Date.format(ms, fmt)
}

export function time_sleepMs(ms: int): void {
    Timer.sleep(ms)
}

/* 毫秒 -> "Xh Ym Zs" 形式 */
export function time_durationText(ms: int): string {
    var total = ms / 1000
    var s = total % 60
    var m = (total / 60) % 60
    var h = total / 3600
    if h > 0 {
        return (string)h + "h " + (string)m + "m " + (string)s + "s"
    }
    if m > 0 {
        return (string)m + "m " + (string)s + "s"
    }
    return (string)s + "s"
}

export function time_formatDate(ms: int): string {
    return Date.format(ms, "%Y-%m-%d")
}

export function time_formatClock(ms: int): string {
    return Date.format(ms, "%H:%M:%S")
}

export function time_formatFull(ms: int): string {
    return Date.format(ms, "%Y-%m-%d %H:%M:%S")
}

/* 毫秒 -> 秒（向下取整） */
export function time_toSeconds(ms: int): int {
    return ms / 1000
}

/* 秒 -> "时:分:秒" */
export function time_clockText(totalSeconds: int): string {
    var t = totalSeconds
    if t < 0 {
        t = 0
    }
    var s = t % 60
    var m = (t / 60) % 60
    var h = t / 3600
    return str_padLeft((string)h, 2, "0") + ":" + str_padLeft((string)m, 2, "0") + ":" +
           str_padLeft((string)s, 2, "0")
}

export function time_isLeapYear(y: int): bool {
    if y % 400 == 0 {
        return true
    }
    if y % 100 == 0 {
        return false
    }
    return y % 4 == 0
}

export function time_daysInMonth(y: int, m: int): int {
    if m == 2 {
        if time_isLeapYear(y) {
            return 29
        }
        return 28
    }
    if m == 4 || m == 6 || m == 9 || m == 11 {
        return 30
    }
    if m < 1 || m > 12 {
        return 0
    }
    return 31
}

/* 计时器：返回耗时（毫秒），用于基准测试 */
export function time_bench(label: string, startMs: int): int {
    var cost = time_elapsedMs(startMs)
    print("[bench] " + label + " " + (string)cost + " ms")
    return cost
}

