// ============================================================================
// YI 标准库 —— time/datetime
//
// 日期与时刻：Date（年/月/日）与 Time（时/分/秒/毫秒）的解析、格式化与计算。
// 纯 YI 实现，不依赖平台层（now/today 走 time_ext 的 now_ms / localtime）。
//
//   var d = Date.parse("2024-02-29")      // 解析（非法日期返回 nil）
//   var t = Time.parse("23:59:58.250")
//   d.format("%Y-%m-%d %a")               // 格式化
//   d.addDays(30) / t.addHours(2)         // 计算（时刻按 24 小时环绕）
//
// 日期 ↔ 纪元天数用 Howard Hinnant 的 civil_from_days / days_from_civil
// （与 modules/os/sys_<os>.y 的 days_from_civil 一致），负数年份前也成立。
//
// 日期格式串：%Y 四位年、%y 两位年、%m 月、%d 日（补零）、%e 日（不补零）、
//             %j 年内第几天、%a 星期缩写（Sun..Sat）、%% 百分号。
// 时刻格式串：%H 时、%M 分、%S 秒（补零）、%L 毫秒（三位）、%% 百分号。
// ============================================================================

import "os"

/* 数字字符 → 数值；非数字返回 -1 */
function date_digit(c: int): int {
    if c >= '0' && c <= '9' {
        return c - 48
    }
    return -1
}

/* 纯数字串 → 整数；空串或含非数字返回 -1 */
function date_atoi(s: string): int {
    if s.length == 0 {
        return -1
    }
    var v = 0
    var i = 0
    while i < s.length {
        var d = date_digit(s.charCodeAt(i))
        if d < '\0' {
            return -1
        }
        v = v * 10 + d
        i += 1
    }
    return v
}

/* 第一个日期分隔符（- / .）的位置；没有返回 -1 */
function date_sep_at(s: string): int {
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == '-' || c == '/' || c == '.' {
            return i
        }
        i += 1
    }
    return -1
}

/* 日期串里时间部分的起点（空格或 'T'）；没有返回 -1 */
function date_time_at(s: string): int {
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == ' ' || c == 'T' {
            return i
        }
        i += 1
    }
    return -1
}

/* 左补零到指定宽度 */
function date_pad(v: int, width: int): string {
    var s = (string)v
    while s.length < width {
        s = "0" + s
    }
    return s
}

/* 某年某月的天数（1..12） */
function date_dim(y: int, m: int): int {
    if m == 2 {
        if (y % 400 == 0) || (y % 4 == 0 && y % 100 != 0) {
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

/* 年月日 → 纪元天数（1970-01-01 = 0） */
function date_days_of(y: int, m: int, d: int): int {
    var yy = y
    if m <= 2 {
        yy -= 1
    }
    var era = yy
    if yy >= 0 {
        era = yy / 400
    } else {
        era = (yy - 399) / 400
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

/* 星期缩写（0 = 周日） */
function date_week_name(w: int): string {
    if w == 0 {
        return "Sun"
    }
    if w == 1 {
        return "Mon"
    }
    if w == 2 {
        return "Tue"
    }
    if w == 3 {
        return "Wed"
    }
    if w == 4 {
        return "Thu"
    }
    if w == 5 {
        return "Fri"
    }
    return "Sat"
}

export class Date {
    var year: int = 1970
    var month: int = 1
    var day: int = 1

    init(y: int, m: int, d: int) {
        this.year = y
        this.month = m
        this.day = d
    }

    /* -------------------------------------------------------------- 构造 */

    /* 解析 "YYYY-MM-DD" / "YYYY/MM/DD" / "YYYY.MM.DD" / "YYYYMMDD"；
     * 后面跟时间部分（空格或 'T'）时只取日期；格式不对返回 nil */
    static function parse(text: string): Date {
        var s = text.trim()
        var cut = date_time_at(s)
        if cut >= 0 {
            s = s.substring(0, cut)
        }
        if s.length == 0 {
            return nil
        }
        var p1 = date_sep_at(s)
        if p1 >= 0 {
            var p2 = date_sep_at(s.substring(p1 + 1, s.length - p1 - 1))
            if p2 < 0 {
                return nil
            }
            var p2abs = p1 + 1 + p2
            var y = date_atoi(s.substring(0, p1))
            var m = date_atoi(s.substring(p1 + 1, p2))
            var d = date_atoi(s.substring(p2abs + 1, s.length - p2abs - 1))
            if y < 0 || m < 0 || d < '\0' {
                return nil
            }
            var r = new Date(y, m, d)
            if !r.isValid() {
                return nil
            }
            return r
        }
        /* 紧凑写法 YYYYMMDD */
        if s.length == 8 {
            var y2 = date_atoi(s.substring(0, 4))
            var m2 = date_atoi(s.substring(4, 2))
            var d2 = date_atoi(s.substring(6, 2))
            if y2 < 0 || m2 < 0 || d2 < 0 {
                return nil
            }
            var r2 = new Date(y2, m2, d2)
            if !r2.isValid() {
                return nil
            }
            return r2
        }
        return nil
    }

    /* 纪元天数 → 日期 */
    static function fromDays(n: int): Date {
        var z = n + 719468
        var era = z
        if z >= 0 {
            era = z / 146097
        } else {
            era = (z - 146096) / 146097
        }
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
            y += 1
        }
        return new Date(y, m, d)
    }

    /* 时间戳（毫秒）→ 本地日期 */
    static function fromMillis(ms: int): Date {
        var tm = os.localtime(ms / 1000)
        return new Date(mem_ld32(tm, 20) + 1900, mem_ld32(tm, 16) + 1, mem_ld32(tm, 12))
    }

    /* 今天（本地时区） */
    static function today(): Date {
        return Date.fromMillis(now_ms())
    }

    /* -------------------------------------------------------------- 查询 */

    /* 纪元天数（1970-01-01 = 0，之前为负） */
    days(): int {
        return date_days_of(this.year, this.month, this.day)
    }

    isValid(): bool {
        if this.month < 1 || this.month > 12 {
            return false
        }
        if this.day < 1 {
            return false
        }
        return this.day <= this.daysInMonth()
    }

    isLeapYear(): bool {
        if this.year % 400 == 0 {
            return true
        }
        if this.year % 100 == 0 {
            return false
        }
        return this.year % 4 == 0
    }

    daysInMonth(): int {
        return date_dim(this.year, this.month)
    }

    /* 星期：0 = 周日，1 = 周一 … 6 = 周六 */
    weekday(): int {
        var d = this.days()
        return ((d % 7) + 11) % 7
    }

    /* 年内第几天（1 起） */
    dayOfYear(): int {
        return this.days() - date_days_of(this.year, 1, 1) + 1
    }

    /* -------------------------------------------------------------- 计算 */

    addDays(n: int): Date {
        return Date.fromDays(this.days() + n)
    }

    /* 加减月份：目标月没有该日时取月末（1-31 + 1 月 → 2-28/29） */
    addMonths(n: int): Date {
        var total = this.year * 12 + (this.month - 1) + n
        var y = total / 12
        var m = total - y * 12
        if m < 0 {
            m += 12
            y -= 1
        }
        var d = this.day
        var dim = date_dim(y, m + 1)
        if d > dim {
            d = dim
        }
        return new Date(y, m + 1, d)
    }

    addYears(n: int): Date {
        return this.addMonths(n * 12)
    }

    /* 相差天数（this - other） */
    diffDays(other: Date): int {
        return this.days() - other.days()
    }

    /* 比较：<0 this 更早，0 同一天，>0 this 更晚 */
    compareTo(other: Date): int {
        return this.days() - other.days()
    }

    equals(other: Date): bool {
        if other == nil {
            return false
        }
        if this.year != other.year {
            return false
        }
        if this.month != other.month {
            return false
        }
        return this.day == other.day
    }

    /* -------------------------------------------------------------- 格式化 */

    /* 按格式串输出：%Y %y %m %d %e %j %a，%% 输出百分号 */
    format(fmt: string): string {
        var out = ""
        var i = 0
        while i < fmt.length {
            var c = fmt.charCodeAt(i)
            if c == '%' && i + 1 < fmt.length {
                var e = fmt.charCodeAt(i + 1)
                if e == 'Y' {
                    out = out + date_pad(this.year, 4)
                } else if e == 'y' {
                    out = out + date_pad(this.year % 100, 2)
                } else if e == 'm' {
                    out = out + date_pad(this.month, 2)
                } else if e == 'd' {
                    out = out + date_pad(this.day, 2)
                } else if e == 'e' {
                    out = out + (string)this.day
                } else if e == 'j' {
                    out = out + date_pad(this.dayOfYear(), 3)
                } else if e == 'a' {
                    out = out + date_week_name(this.weekday())
                } else if e == '%' {
                    out = out + "%"
                } else {
                    out = out + "%" + fmt.substring(i + 1, 1)
                }
                i += 2
            } else {
                out = out + fmt.substring(i, 1)
                i += 1
            }
        }
        return out
    }

    toString(): string {
        return this.format("%Y-%m-%d")
    }
}

/* 数字字符 → 数值；非数字返回 -1 */
function clock_digit(c: int): int {
    if c >= '0' && c <= '9' {
        return c - 48
    }
    return -1
}

/* 纯数字串 → 整数；空串或含非数字返回 -1 */
function clock_atoi(s: string): int {
    if s.length == 0 {
        return -1
    }
    var v = 0
    var i = 0
    while i < s.length {
        var d = clock_digit(s.charCodeAt(i))
        if d < '\0' {
            return -1
        }
        v = v * 10 + d
        i += 1
    }
    return v
}

/* 左补零到指定宽度 */
function clock_pad(v: int, width: int): string {
    var s = (string)v
    while s.length < width {
        s = "0" + s
    }
    return s
}

export class Time {
    var hour: int = 0
    var minute: int = 0
    var second: int = 0
    var millis: int = 0

    init(h: int, m: int, s: int, ms: int) {
        this.hour = h
        this.minute = m
        this.second = s
        this.millis = ms
    }

    /* -------------------------------------------------------------- 构造 */

    /* 时分（秒/毫秒为 0） */
    static function of(h: int, m: int): Time {
        return new Time(h, m, 0, 0)
    }

    /* 解析 "HH:MM" / "HH:MM:SS" / "HH:MM:SS.mmm"（毫秒也接受两位）；
     * 格式或范围不对返回 nil */
    static function parse(text: string): Time {
        var s = text.trim()
        if s.length == 0 {
            return nil
        }
        var c1 = s.indexOf(":")
        if c1 < 0 {
            return nil
        }
        var rest = s.substring(c1 + 1, s.length - c1 - 1)
        var c2 = rest.indexOf(":")
        var h = clock_atoi(s.substring(0, c1))
        var m = clock_atoi(rest)
        var sec = 0
        var ms = 0
        if c1 >= 0 && c2 >= 0 {
            m = clock_atoi(rest.substring(0, c2))
            var tail = rest.substring(c2 + 1, rest.length - c2 - 1)
            var dot = tail.indexOf(".")
            if dot < 0 {
                dot = tail.indexOf(",")
            }
            if dot >= 0 {
                sec = clock_atoi(tail.substring(0, dot))
                var frac = tail.substring(dot + 1, tail.length - dot - 1)
                var f = clock_atoi(frac)
                if f < 0 {
                    return nil
                }
                if frac.length == 1 {
                    f = f * 100
                } else if frac.length == 2 {
                    f = f * 10
                } else if frac.length > 3 {
                    f = f / 10
                }
                ms = f
            } else {
                sec = clock_atoi(tail)
            }
        }
        if h < 0 || m < 0 || sec < 0 {
            return nil
        }
        var r = new Time(h, m, sec, ms)
        if !r.isValid() {
            return nil
        }
        return r
    }

    /* 一天内的毫秒数 → 时刻（越界按 24 小时取模） */
    static function fromTotalMillis(total: int): Time {
        var dayMs = 86400000
        var t = total % dayMs
        if t < 0 {
            t += dayMs
        }
        var h = t / 3600000
        var rem = t - h * 3600000
        var m = rem / 60000
        rem = rem - m * 60000
        var s = rem / 1000
        return new Time(h, m, s, rem - s * 1000)
    }

    /* 时间戳（毫秒）→ 本地时刻 */
    static function fromMillis(ms: int): Time {
        var tm = os.localtime(ms / 1000)
        var frac = ms % 1000
        if frac < 0 {
            frac += 1000
        }
        return new Time(mem_ld32(tm, 8), mem_ld32(tm, 4), mem_ld32(tm, 0), frac)
    }

    /* 现在（本地时区） */
    static function now(): Time {
        return Time.fromMillis(now_ms())
    }

    /* -------------------------------------------------------------- 查询 */

    isValid(): bool {
        if this.hour < 0 || this.hour > 23 {
            return false
        }
        if this.minute < 0 || this.minute > 59 {
            return false
        }
        if this.second < 0 || this.second > 59 {
            return false
        }
        return this.millis >= 0 && this.millis <= 999
    }

    /* 一天内的毫秒数 */
    totalMillis(): int {
        return ((this.hour * 60 + this.minute) * 60 + this.second) * 1000 + this.millis
    }

    totalSeconds(): int {
        return this.totalMillis() / 1000
    }

    /* -------------------------------------------------------------- 计算 */

    addSeconds(n: int): Time {
        return Time.fromTotalMillis(this.totalMillis() + n * 1000)
    }

    addMinutes(n: int): Time {
        return this.addSeconds(n * 60)
    }

    addHours(n: int): Time {
        return this.addSeconds(n * 3600)
    }

    /* 相差毫秒（this - other，不做 24 小时环绕） */
    diffMillis(other: Time): int {
        return this.totalMillis() - other.totalMillis()
    }

    diffSeconds(other: Time): int {
        return this.diffMillis(other) / 1000
    }

    /* 比较：<0 this 更早，0 相同，>0 this 更晚 */
    compareTo(other: Time): int {
        return this.totalMillis() - other.totalMillis()
    }

    equals(other: Time): bool {
        if other == nil {
            return false
        }
        return this.totalMillis() == other.totalMillis()
    }

    /* -------------------------------------------------------------- 格式化 */

    /* 按格式串输出：%H %M %S %L，%% 输出百分号 */
    format(fmt: string): string {
        var out = ""
        var i = 0
        while i < fmt.length {
            var c = fmt.charCodeAt(i)
            if c == '%' && i + 1 < fmt.length {
                var e = fmt.charCodeAt(i + 1)
                if e == 'H' {
                    out = out + clock_pad(this.hour, 2)
                } else if e == 'M' {
                    out = out + clock_pad(this.minute, 2)
                } else if e == 'S' {
                    out = out + clock_pad(this.second, 2)
                } else if e == 'L' {
                    out = out + clock_pad(this.millis, 3)
                } else if e == '%' {
                    out = out + "%"
                } else {
                    out = out + "%" + fmt.substring(i + 1, 1)
                }
                i += 2
            } else {
                out = out + fmt.substring(i, 1)
                i += 1
            }
        }
        return out
    }

    toString(): string {
        var s = this.format("%H:%M:%S")
        if this.millis != 0 {
            return s + "." + clock_pad(this.millis, 3)
        }
        return s
    }
}
