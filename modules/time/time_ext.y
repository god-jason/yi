// ============================================================================
// YI 标准库 —— time/time_ext
// 时间工具（平台无关）。原 Date 内建命名空间已删除，改由本包提供：
//   now / now_ms / elapsed_ms    当前时间与耗时（毫秒，走 os.now()）
//   format_ms / format_now       按 "%Y-%m-%d %H:%M:%S" 等格式输出
//   sleep_ms                     休眠（走 os.sleep）
// ============================================================================

import "core"
import "os"

/* 当前时间戳（毫秒） */
export function now(): int {
    return os.now() * 1000
}

export function now_ms(): int {
    return now()
}

export function elapsed_ms(startMs: int): int {
    return now() - startMs
}

/* 按格式输出时间戳（毫秒）；支持 %Y %y %m %d %H %M %S %j %e，其余原样输出 */
function fmt_time(ms: int, fmt: string): string {
    var tm = os.localtime(ms / 1000)
    if tm == 0 {
        return ""
    }
    var buf = rt_alloc(512)
    var o = 0
    var n = fmt.length
    var i = 0
    while i < n && o < 500 {
        var c = fmt.charCodeAt(i)
        if c != '%' {
            *((Ptr<byte>)((int)buf + o)) = c
            o += 1
            i += 1
        } else {
            i += 1
            if i >= n {
                break
            }
            var e = fmt.charCodeAt(i)
            if e == 'Y' {
                /* %Y：四位年 */
                o = mem_put_num(buf, o, mem_ld32(tm, 20) + 1900, 4)
            } else if e == 'y' {
                o = mem_put_num(buf, o, (mem_ld32(tm, 20) + 1900) - ((mem_ld32(tm, 20) + 1900) / 100) * 100, 2)
            } else if e == 'm' {
                o = mem_put_num(buf, o, mem_ld32(tm, 16) + 1, 2)
            } else if e == 'd' {
                o = mem_put_num(buf, o, mem_ld32(tm, 12), 2)
            } else if e == 'H' {
                o = mem_put_num(buf, o, mem_ld32(tm, 8), 2)
            } else if e == 'M' {
                o = mem_put_num(buf, o, mem_ld32(tm, 4), 2)
            } else if e == 'S' {
                o = mem_put_num(buf, o, mem_ld32(tm, 0), 2)
            } else if e == 'j' {
                o = mem_put_num(buf, o, mem_ld32(tm, 28) + 1, 3)
            } else if e == 'e' {
                o = mem_put_num(buf, o, mem_ld32(tm, 12), 2)
            } else {
                *((Ptr<byte>)((int)buf + o)) = e
                o += 1
            }
            i += 1
        }
    }
    var s = String.fromCStringN(buf, o)
    rt_free(buf)
    return s
}

/* 按格式输出当前时间，fmt 形如 "%Y-%m-%d %H:%M:%S" */
export function format_now(fmt: string): string {
    return fmt_time(now(), fmt)
}

export function format_ms(ms: int, fmt: string): string {
    return fmt_time(ms, fmt)
}

/* 格式化时间戳（毫秒），原 Date.format */
export function time_format(ms: int, fmt: string): string {
    return fmt_time(ms, fmt)
}

export function sleep_ms(ms: int): void {
    os.sleep(ms)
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
    return core.str_pad_left((string)h, 2, "0") + ":" + core.str_pad_left((string)m, 2, "0") + ":" +
           core.str_pad_left((string)s, 2, "0")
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

