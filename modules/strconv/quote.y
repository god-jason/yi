// ============================================================================
// YI 标准库 —— strconv/quote
//
// 带转义的引号字符串（JSON/YAML 字面量生成与还原）：
//   quote(s)     生成 "..."（转义 \" \\ \n \r \t）
//   unquote(s)   去掉首尾引号并还原转义
// ============================================================================

export function quote(s: string): string {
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

/* 去掉首尾引号并还原转义 */
export function unquote(s: string): string {
    var t = s.trim()
    var start = 0
    var end = t.length
    if end > 1 && t.charCodeAt(0) == '"' && t.charCodeAt(end - 1) == '"' {
        start = 1
        end = end - 1
    }
    var out = ""
    var i = start
    while i < end {
        var c = t.charCodeAt(i)
        if c == '\\' && i + 1 < end {
            var e = t.charCodeAt(i + 1)
            if e == 'n' {
                out = out + "\n"
            } else if e == 'r' {
                out = out + "\r"
            } else if e == 't' {
                out = out + "\t"
            } else if e == '"' {
                out = out + "\""
            } else if e == '\\' {
                out = out + "\\"
            } else {
                out = out + t.substring(i + 1, 1)
            }
            i += 2
        } else {
            out = out + t.substring(i, 1)
            i += 1
        }
    }
    return out
}

/* 十进制位数（0 算 1 位） */
