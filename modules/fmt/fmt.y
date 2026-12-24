// ============================================================================
// YI 标准库 —— fmt
//
// 文本格式化（平台无关）：printf / sprintf、整数宽度对齐、任意进制、浮点、
// 千分位、字节单位、百分号、科学计数法、时长与人眼可读的数量。
//
// 名字不带包名前缀：printf / sprintf / num_hex / int_right …
// 浮点格式化复用 strconv 的 format_float。
// ============================================================================

import "strconv"
import "math"
import "os"

/* 右对齐（左侧补空格） */
export function int_right(v: int, width: int): string {
    var out = (string)v
    while out.length < width {
        out = " " + out
    }
    return out
}

/* 左对齐（右侧补空格） */
export function int_left(v: int, width: int): string {
    var out = (string)v
    while out.length < width {
        out = out + " "
    }
    return out
}

/* 右侧补 0 到指定宽度 */
export function int_zero(v: int, width: int): string {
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
export function int_base(v: int, base: int, width: int): string {
    var txt = strconv.itoa_base(v, base)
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

export function num_bin(v: int, width: int): string {
    return int_base(v, 2, width)
}

export function num_oct(v: int, width: int): string {
    return int_base(v, 8, width)
}

export function num_hex(v: int, width: int): string {
    return int_base(v, 16, width)
}

/* 浮点定点 */
export function num_float(v: float64, prec: int): string {
    return strconv.format_float(v, prec)
}

/* 科学计数法 */
export function num_sci(v: float64, prec: int): string {
    return strconv.format_sci(v, prec)
}

/* 千分位整数：1234567 -> 1,234,567 */
export function num_thousands(v: int): string {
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
export function num_float_thousands(v: float64, prec: int): string {
    var neg = v < 0.0
    var x = v
    if neg {
        x = -x
    }
    var scaleInt = strconv.pow10_int(prec)
    var scaled = (int)math.round(x * (float64)scaleInt)
    var ipart = scaled / scaleInt
    var fpart = scaled % scaleInt
    var out = num_thousands(ipart)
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
export function num_bytes(n: int): string {
    if n < 0 {
        return "-" + num_bytes(-n)
    }
    if n < 1024 {
        return (string)n + " B"
    }
    var units: Vector<string> = ["KB", "MB", "GB", "TB"]
    var v = (float64)n
    var u = 0
    while v >= 1024.0 && u < 3 {
        v = v / 1024.0
        u += 1
    }
    return strconv.format_float(v, 2) + " " + units[u - 1]
}

/* 比例（0..1）-> 百分号文本 */
export function num_percent(ratio: float64, prec: int): string {
    return strconv.format_float(ratio * 100.0, prec) + "%"
}

/* 秒数 -> 1h02m03s / 2m03s / 45s */
export function duration_text(sec: int): string {
    var s = sec
    if s < 0 {
        s = 0
    }
    var h = s / 3600
    var m = (s % 3600) / 60
    var ss = s % 60
    if h > 0 {
        return (string)h + "h" + int_zero(m, 2) + "m" + int_zero(ss, 2) + "s"
    }
    if m > 0 {
        return (string)m + "m" + int_zero(ss, 2) + "s"
    }
    return (string)ss + "s"
}

/* 字符串补位：左侧 / 右侧 / 居中 */
export function left_align(s: string, width: int): string {
    var out = s
    while out.length < width {
        out = out + " "
    }
    return out
}

export function right_align(s: string, width: int): string {
    var out = s
    while out.length < width {
        out = " " + out
    }
    return out
}

export function center(s: string, width: int): string {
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

/* 固定两列的简单表格行（左列左对齐、右列右对齐） */
export function row2(left: string, right: string, total: int): string {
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

/* ---------------------------------------------------------------- printf */

/* 按宽度补位：left 右补空格，zero 在符号后补 0 */
function pad_text(text: string, width: int, left: bool, zero: bool): string {
    if width <= text.length {
        return text
    }
    var pad = width - text.length
    var out = text
    var k = 0
    if left {
        while k < pad {
            out = out + " "
            k += 1
        }
        return out
    }
    if zero && text.length > 0 {
        var c0 = text.charCodeAt(0)
        var sign = ""
        var rest = text
        if c0 == '-' || c0 == '+' {
            sign = text.substring(0, 1)
            rest = text.substring(1, text.length - 1)
        }
        while k < pad {
            rest = "0" + rest
            k += 1
        }
        return sign + rest
    }
    while k < pad {
        out = " " + out
        k += 1
    }
    return out
}

/* 单个 %x 的编码（转义成 JSON/YAML 友好的双引号文本） */
function quote_text(s: string): string {
    var out = "\""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == '"' {
            out = out + "\\\""
        } else if c == '\\' {
            out = out + "\\\\"
        } else if c == '\n' {
            out = out + "\\n"
        } else if c == '\r' {
            out = out + "\\r"
        } else if c == '\t' {
            out = out + "\\t"
        } else {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out + "\""
}

/* 格式化拼接：
 *   %s 原样、%q 引号转义、%c 原样、%% 百分号
 *   支持 - 左对齐、0 补零、+ 正号、宽度、.精度
 * 变参只接受 string：数值请先在调用点用 Integer/Float.toString 转换，
 * 语言层不再有 any 类型，因此这里不做按类型分派的数值格式化。 */
export function sprintf_va(format: string, args: Vector<string>): string {
    var out = ""
    var ai = 0
    var i = 0
    while i < format.length {
        var c = format.charCodeAt(i)
        if c != '%' {
            out = out + format.substring(i, 1)
            i += 1
            continue
        }
        i += 1
        if i >= format.length {
            out = out + "%"
            break
        }
        var left = false
        var zero = false
        var plus = false
        var width = 0
        var prec = -1
        var ch = format.charCodeAt(i)
        while ch == '-' || ch == '0' || ch == '+' || ch == ' ' {
            if ch == '-' {
                left = true
            } else if ch == '0' {
                zero = true
            } else if ch == '+' {
                plus = true
            }
            i += 1
            if i >= format.length {
                break
            }
            ch = format.charCodeAt(i)
        }
        while ch >= '0' && ch <= '9' {
            width = width * 10 + (ch - 48)
            i += 1
            if i >= format.length {
                break
            }
            ch = format.charCodeAt(i)
        }
        if ch == '.' {
            i += 1
            prec = 0
            if i < format.length {
                ch = format.charCodeAt(i)
            }
            while ch >= '0' && ch <= '9' {
                prec = prec * 10 + (ch - 48)
                i += 1
                if i >= format.length {
                    break
                }
                ch = format.charCodeAt(i)
            }
        }
        if i >= format.length {
            break
        }
        ch = format.charCodeAt(i)
        if ch == '%' {
            out = out + pad_text("%", width, left, zero)
            i += 1
            continue
        }
        var arg = ""
        if ai < args.length {
            arg = args[ai]
        }
        ai += 1
        var text = ""
        if ch == 'q' {
            text = quote_text(arg)
        } else if ch == 'x' || ch == 'X' || ch == 'o' || ch == 'b' {
            /* 实参在调用点已转成十进制文本：这里解析回整数再按进制输出 */
            var base = 16
            if ch == 'o' {
                base = 8
            } else if ch == 'b' {
                base = 2
            }
            text = strconv.itoa_base(strconv.atoi(arg), base)
            if ch == 'X' {
                text = text.toUpperCase()
            }
        } else if ch == 'f' || ch == 'F' || ch == 'e' || ch == 'E' ||
                  ch == 'g' || ch == 'G' {
            var float_prec = prec
            if float_prec < 0 {
                float_prec = 6
            }
            var float_value = strconv.parse_float(arg)
            if ch == 'f' || ch == 'F' {
                text = strconv.format_float(float_value, float_prec)
            } else if ch == 'e' || ch == 'E' {
                text = strconv.format_sci(float_value, float_prec)
            } else {
                text = strconv.format_float_g(float_value)
            }
            if ch == 'F' || ch == 'E' || ch == 'G' {
                text = text.toUpperCase()
            }
        } else if ch == 's' || ch == 'c' || ch == 'd' || ch == 'i' {
            /* 整型/字符串/字符：调用点已转成文本，按原样输出 */
            text = arg
        } else {
            text = "%" + format.substring(i, 1)
        }
        out = out + pad_text(text, width, left, zero)
        i += 1
    }
    return out
}

/* 变参版本：把实参当作 Vector<string> 传入（便于转发） */
export function sprintf(format: string, ...args: string): string {
    return sprintf_va(format, args)
}

/* 格式化并输出到标准输出（不带换行，与 C 的 printf 一致） */
export function printf(format: string, ...args: string) {
    os.write_stdout(sprintf_va(format, args))
}
