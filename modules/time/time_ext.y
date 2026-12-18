// ============================================================================
// YI 标准库 —— time/time_ext
// 时间工具（平台无关），包装内建 Date / Timer。
// ============================================================================

function time_nowMs(): int {
    return Date.now()
}

function time_elapsedMs(startMs: int): int {
    return Date.now() - startMs
}

/* 按格式输出当前时间，fmt 形如 "%Y-%m-%d %H:%M:%S"（由运行时实现） */
function time_formatNow(fmt: string): string {
    return Date.format(Date.now(), fmt)
}

function time_formatMs(ms: int, fmt: string): string {
    return Date.format(ms, fmt)
}

function time_sleepMs(ms: int): void {
    Timer.sleep(ms)
}

/* 毫秒 -> "Xh Ym Zs" 形式 */
function time_durationText(ms: int): string {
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
