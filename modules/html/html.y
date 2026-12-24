// ============================================================================
// YI 标准库 —— html
//
// HTML 文本处理（平台无关）：
//   escape(s)            & < > " ' 转义
//   unescape(s)          还原命名实体与 &#NN; / &#xHH;
//   strip_tags(s)         去掉所有标签，保留文本
//   collapse_whitespace   连续空白折叠为单个空格
//   element(tag, text)   <tag>转义后的文本</tag>
//   attr(name, value)    name="转义后的值"
//   link(href, text)     <a href="...">...</a>
//
// 名字不带包名前缀：escape / strip_tags / element …
// ============================================================================

import "strconv"
import "unicode"

export function escape(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == '&' {
            out = out + "&amp;"
        } else if c == '<' {
            out = out + "&lt;"
        } else if c == '>' {
            out = out + "&gt;"
        } else if c == '"' {
            out = out + "&quot;"
        } else if c == '\'' {
            out = out + "&#39;"
        } else {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out
}

/* 查找实体结束位置（找不到返回 -1） */
function html_entityEnd(s: string, start: int): int {
    var i = start
    while i < s.length && i - start <= 12 {
        if s.charCodeAt(i) == ';' {
            return i
        }
        i += 1
    }
    return -1
}

export function unescape(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c != '&' {
            out = out + s.substring(i, 1)
            i += 1
            continue
        }
        var end = html_entityEnd(s, i + 1)
        if end < 0 {
            out = out + "&"
            i += 1
            continue
        }
        var name = s.substring(i + 1, end - i - 1)
        i = end + 1
        if name == "amp" {
            out = out + "&"
        } else if name == "lt" {
            out = out + "<"
        } else if name == "gt" {
            out = out + ">"
        } else if name == "quot" {
            out = out + "\""
        } else if name == "apos" {
            out = out + "'"
        } else if name == "nbsp" {
            out = out + " "
        } else if name.startsWith("#") {
            var cp = 0
            if name.length > 1 && (name.charCodeAt(1) == 'x' || name.charCodeAt(1) == 'X') {
                cp = strconv.parse_int(name.substring(2, name.length - 2), 16)
            } else {
                cp = strconv.parse_int(name.substring(1, name.length - 1), 10)
            }
            out = out + unicode.uni_utf8_encode(cp)
        } else {
            out = out + "&" + name + ";"
        }
    }
    return out
}

/* 去掉 <...> 标签；注释与脚本内容一并按标签处理 */
export function strip_tags(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == '<' {
            i += 1
            while i < s.length && s.charCodeAt(i) != '>' {
                i += 1
            }
            if i < s.length {
                i += 1
            }
        } else {
            out = out + s.substring(i, 1)
            i += 1
        }
    }
    return out
}

/* 连续空白（空格/换行/制表）折叠为单个空格并去掉首尾空白 */
export function collapse_whitespace(s: string): string {
    var out = ""
    var pendingSpace = false
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
            pendingSpace = true
        } else {
            if pendingSpace && out.length > 0 {
                out = out + " "
            }
            pendingSpace = false
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out
}

export function element(tag: string, text: string): string {
    return "<" + tag + ">" + escape(text) + "</" + tag + ">"
}

export function attr(name: string, value: string): string {
    return name + "=\"" + escape(value) + "\""
}

export function link(href: string, text: string): string {
    return "<a href=\"" + escape(href) + "\">" + escape(text) + "</a>"
}

/* 纯文本 -> 简单段落 HTML（按空行分段） */
export function paragraphs(text: string): string {
    var lines = collapse_whitespace(text)
    var out = ""
    var parts = lines.split("\n")
    var i = 0
    while i < parts.length {
        var p = collapse_whitespace(parts[i])
        if p.length > 0 {
            out = out + element("p", p)
        }
        i += 1
    }
    return out
}
