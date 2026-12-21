// ============================================================================
// YI 标准库 —— time/time_ext
// 时间工具（平台无关）。原 Date 内建命名空间已删除，改由本包提供
// （now_ms / format_ms 等，底层是运行时的 rt_time_*）。
// ============================================================================

/* 当前时间戳（毫秒） */
export function now(): int {
    return rt_time_now()
}

export function now_ms(): int {
    return rt_time_now()
}

export function elapsed_ms(startMs: int): int {
    return rt_time_now() - startMs
}

/* 按格式输出当前时间，fmt 形如 "%Y-%m-%d %H:%M:%S"（由运行时实现） */
export function format_now(fmt: string): string {
    return rt_time_format(rt_time_now(), fmt)
}

export function format_ms(ms: int, fmt: string): string {
    return rt_time_format(ms, fmt)
}

/* 格式化时间戳（毫秒），原 Date.format */
export function time_format(ms: int, fmt: string): string {
    return rt_time_format(ms, fmt)
}

export function sleep_ms(ms: int): void {
    rt_timer_sleep(ms)
}

/* 毫秒 -> "Xh Ym Zs" 形式 */
export function duration_ms_text(ms: int): string {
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

export function format_date(ms: int): string {
    return format_ms(ms, "%Y-%m-%d")
}

export function format_clock(ms: int): string {
    return format_ms(ms, "%H:%M:%S")
}

export function format_full(ms: int): string {
    return format_ms(ms, "%Y-%m-%d %H:%M:%S")
}

/* 毫秒 -> 秒（向下取整） */
export function to_seconds(ms: int): int {
    return ms / 1000
}

/* 秒 -> "时:分:秒" */
export function clock_text(totalSeconds: int): string {
    var t = totalSeconds
    if t < 0 {
        t = 0
    }
    var s = t % 60
    var m = (t / 60) % 60
    var h = t / 3600
    return str_pad_left((string)h, 2, "0") + ":" + str_pad_left((string)m, 2, "0") + ":" +
           str_pad_left((string)s, 2, "0")
}

export function is_leap_year(y: int): bool {
    if y % 400 == 0 {
        return true
    }
    if y % 100 == 0 {
        return false
    }
    return y % 4 == 0
}

export function days_in_month(y: int, m: int): int {
    if m == 2 {
        if is_leap_year(y) {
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
export function bench(label: string, startMs: int): int {
    var cost = elapsed_ms(startMs)
    print("[bench] " + label + " " + (string)cost + " ms")
    return cost
}

