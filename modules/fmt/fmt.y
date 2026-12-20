// ============================================================================
// YI 标准库 —— fmt
//
// 文本格式化（平台无关）：整数宽度对齐、任意进制、浮点、千分位、字节单位、
// 百分号、科学计数法、时长与人眼可读的数量。
//
// 所有名字以 fmt_ 前缀；浮点格式化复用 strconv 的 sc_formatFloat。
// ============================================================================

/* 右对齐（左侧补空格） */
export function fmt_intRight(v: int, width: int): string {
    var out = (string)v
    while out.length < width {
        out = " " + out
    }
    return out
}

/* 左对齐（右侧补空格） */
export function fmt_intLeft(v: int, width: int): string {
    var out = (string)v
    while out.length < width {
        out = out + " "
    }
    return out
}

/* 右侧补 0 到指定宽度 */
export function fmt_intZero(v: int, width: int): string {
    var txt = (string)v
    var neg = false
    if txt.startsWith("-") {
        neg = true
        txt = txt.substring(1, txt.length - 1)
    }
    while txt.length < width {
        txt = "0" + txt
    }
    if neg {
        return "-" + txt
    }
    return txt
}

/* 任意进制 + 宽度补 0（前缀 0x/0b/0o 单独由调用方加） */
export function fmt_intBase(v: int, base: int, width: int): string {
    var txt = sc_itoaBase(v, base)
    var neg = false
    if txt.startsWith("-") {
        neg = true
        txt = txt.substring(1, txt.length - 1)
    }
    while txt.length < width {
        txt = "0" + txt
    }
    if neg {
        return "-" + txt
    }
    return txt
}

export function fmt_bin(v: int, width: int): string {
    return fmt_intBase(v, 2, width)
}

export function fmt_oct(v: int, width: int): string {
    return fmt_intBase(v, 8, width)
}

export function fmt_hex(v: int, width: int): string {
    return fmt_intBase(v, 16, width)
}

/* 浮点定点 */
export function fmt_float(v: float, prec: int): string {
    return sc_formatFloat(v, prec)
}

/* 科学计数法 */
export function fmt_sci(v: float, prec: int): string {
    return sc_formatSci(v, prec)
}

/* 千分位整数：1234567 -> 1,234,567 */
export function fmt_thousands(v: int): string {
    var neg = v < 0
    var n = v
    if neg {
        n = -n
    }
    var digits = (string)n
    var out = ""
    var count = 0
    var i = digits.length - 1
    while i >= 0 {
        if count > 0 && count % 3 == 0 {
            out = "," + out
        }
        out = digits.substring(i, 1) + out
        count += 1
        i -= 1
    }
    if neg {
        return "-" + out
    }
    return out
}

/* 千分位浮点 */
export function fmt_floatThousands(v: float, prec: int): string {
    var neg = v < 0.0
    var x = v
    if neg {
        x = -x
    }
    var scaleInt = sc_pow10Int(prec)
    var scaled = (int)Math.round(x * (float)scaleInt)
    var ipart = scaled / scaleInt
    var fpart = scaled % scaleInt
    var out = fmt_thousands(ipart)
    if prec > 0 {
        var fs = (string)fpart
        while fs.length < prec {
            fs = "0" + fs
        }
        out = out + "." + fs
    }
    if neg && scaled != 0 {
        out = "-" + out
    }
    return out
}

/* 字节数 -> 人类可读单位（B / KB / MB / GB / TB，1024 进制） */
export function fmt_bytes(n: int): string {
    if n < 0 {
        return "-" + fmt_bytes(-n)
    }
    if n < 1024 {
        return (string)n + " B"
    }
    var units: Vector<string> = ["KB", "MB", "GB", "TB"]
    var v = (float)n
    var u = 0
    while v >= 1024.0 && u < 3 {
        v = v / 1024.0
        u += 1
    }
    return sc_formatFloat(v, 2) + " " + units[u - 1]
}

/* 比例（0..1）-> 百分号文本 */
export function fmt_percent(ratio: float, prec: int): string {
    return sc_formatFloat(ratio * 100.0, prec) + "%"
}

/* 秒数 -> 1h02m03s / 2m03s / 45s */
export function fmt_duration(sec: int): string {
    var s = sec
    if s < 0 {
        s = 0
    }
    var h = s / 3600
    var m = (s % 3600) / 60
    var ss = s % 60
    if h > 0 {
        return (string)h + "h" + fmt_intZero(m, 2) + "m" + fmt_intZero(ss, 2) + "s"
    }
    if m > 0 {
        return (string)m + "m" + fmt_intZero(ss, 2) + "s"
    }
    return (string)ss + "s"
}

/* 字符串补位：左侧 / 右侧 / 居中 */
export function fmt_leftAlign(s: string, width: int): string {
    var out = s
    while out.length < width {
        out = out + " "
    }
    return out
}

export function fmt_rightAlign(s: string, width: int): string {
    var out = s
    while out.length < width {
        out = " " + out
    }
    return out
}

export function fmt_center(s: string, width: int): string {
    var out = s
    var left = true
    while out.length < width {
        if left {
            out = " " + out
        } else {
            out = out + " "
        }
        left = !left
    }
    return out
}

/* 布尔文本 */
export function fmt_bool(b: bool): string {
    if b {
        return "true"
    }
    return "false"
}

/* 固定两列的简单表格行（左列左对齐、右列右对齐） */
export function fmt_row2(left: string, right: string, total: int): string {
    var gap = total - left.length - right.length
    if gap < 0 {
        gap = 0
    }
    var out = left
    var i = 0
    while i < gap {
        out = out + " "
        i += 1
    }
    return out + right
}
