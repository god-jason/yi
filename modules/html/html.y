// ============================================================================
// YI 标准库 —— html
//
// HTML 文本处理（平台无关）：
//   html_escape(s)            & < > " ' 转义
//   html_unescape(s)          还原命名实体与 &#NN; / &#xHH;
//   html_stripTags(s)         去掉所有标签，保留文本
//   html_collapseWhitespace   连续空白折叠为单个空格
//   html_element(tag, text)   <tag>转义后的文本</tag>
//   html_attr(name, value)    name="转义后的值"
//   html_link(href, text)     <a href="...">...</a>
//
// 所有名字以 html_ 前缀。
// ============================================================================

export function html_escape(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == 38 {
            out = out + "&amp;"
        } else if c == 60 {
            out = out + "&lt;"
        } else if c == 62 {
            out = out + "&gt;"
        } else if c == 34 {
            out = out + "&quot;"
        } else if c == 39 {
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
        if s.charCodeAt(i) == 59 {
            return i
        }
        i += 1
    }
    return -1
}

export function html_unescape(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c != 38 {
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
            if name.length > 1 && (name.charCodeAt(1) == 120 || name.charCodeAt(1) == 88) {
                cp = sc_parseInt(name.substring(2, name.length - 2), 16)
            } else {
                cp = sc_parseInt(name.substring(1, name.length - 1), 10)
            }
            out = out + uni_utf8Encode(cp)
        } else {
            out = out + "&" + name + ";"
        }
    }
    return out
}

/* 去掉 <...> 标签；注释与脚本内容一并按标签处理 */
export function html_stripTags(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == 60 {
            i += 1
            while i < s.length && s.charCodeAt(i) != 62 {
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
export function html_collapseWhitespace(s: string): string {
    var out = ""
    var pendingSpace = false
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == 32 || c == 9 || c == 10 || c == 13 {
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

export function html_element(tag: string, text: string): string {
    return "<" + tag + ">" + html_escape(text) + "</" + tag + ">"
}

export function html_attr(name: string, value: string): string {
    return name + "=\"" + html_escape(value) + "\""
}

export function html_link(href: string, text: string): string {
    return "<a href=\"" + html_escape(href) + "\">" + html_escape(text) + "</a>"
}

/* 纯文本 -> 简单段落 HTML（按空行分段） */
export function html_paragraphs(text: string): string {
    var lines = html_collapseWhitespace(text)
    var out = ""
    var parts = lines.split("\n")
    var i = 0
    while i < parts.length {
        var p = html_collapseWhitespace(parts[i])
        if p.length > 0 {
            out = out + html_element("p", p)
        }
        i += 1
    }
    return out
}
