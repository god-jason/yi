// ============================================================================
// YI 标准库 —— encoding/xml
//
// XML 文本工具（纯 YI 实现，够用于配置/报文拼接与轻量解析）：
//   xml_escape / xml_unescape     转义与还原（& < > " '）
//   xml_element(name, text)       <name>text</name>
//   xml_attr(name, value)         name="value"
//   xml_tag(name, attrs, kids)    带属性的元素，kids 为子元素文本列表
//   xml_document(root, kids)      带 <?xml ...?> 声明的完整文档
//   xml_get(text, tag)            取第一个 <tag> 的内部文本（已去标签）
//   xml_text(text)                去掉全部标签并还原实体
//   xml_has(text, tag)            是否包含某个元素
// ============================================================================

import "strconv"

import "unicode"

/* 从 from 开始查找子串（String.indexOf 不支持起始偏移） */
function xml_find(text: string, sub: string, from: int): int {
    var i = from
    if i < 0 {
        i = 0
    }
    while i + sub.length <= text.length {
        if text.substring(i, sub.length) == sub {
            return i
        }
        i += 1
    }
    return -1
}

export function xml_escape(s: string): string {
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
            out = out + "&apos;"
        } else {
            out = out + s.substring(i, 1)
        }
        i += 1
    }
    return out
}

/* 实体还原（含 &#NN; / &#xNN; 数字实体） */
export function xml_unescape(s: string): string {
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c != '&' {
            out = out + s.substring(i, 1)
            i += 1
            continue
        }
        var semi = xml_find(s, ";", i + 1)
        if semi < 0 {
            out = out + s.substring(i, 1)
            i += 1
            continue
        }
        var body = s.substring(i + 1, semi - i - 1)
        if body == "amp" {
            out = out + "&"
        } else if body == "lt" {
            out = out + "<"
        } else if body == "gt" {
            out = out + ">"
        } else if body == "quot" {
            out = out + "\""
        } else if body == "apos" {
            out = out + "'"
        } else if body.startsWith("#x") || body.startsWith("#X") {
            out = out + unicode.uni_utf8_encode(strconv.parse_int(body.substring(2, body.length - 2), 16))
        } else if body.startsWith("#") {
            out = out + unicode.uni_utf8_encode(strconv.parse_int(body.substring(1, body.length - 1), 10))
        } else {
            out = out + "&" + body + ";"
        }
        i = semi + 1
    }
    return out
}

export function xml_element(name: string, text: string): string {
    return "<" + name + ">" + xml_escape(text) + "</" + name + ">"
}

export function xml_attr(name: string, value: string): string {
    return name + "=\"" + xml_escape(value) + "\""
}

/* 带属性的元素；attrs 是 xml_attr(...) 的结果列表 */
export function xml_tag(name: string, attrs: Vector<string>, kids: Vector<string>): string {
    var head = "<" + name
    for a in attrs {
        head = head + " " + a
    }
    if kids.length == 0 {
        return head + "/>"
    }
    var body = ""
    for k in kids {
        body = body + k
    }
    return head + ">" + body + "</" + name + ">"
}

/* 完整文档：声明 + 根元素 */
export function xml_document(root: string, kids: Vector<string>): string {
    return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
           xml_tag(root, [], kids) + "\n"
}

/* 第一个 <tag ...>...</tag> 的内部文本（去掉其中标签后还原实体） */
export function xml_get(text: string, tag: string): string {
    var open = xml_find(text, "<" + tag, 0)
    if open < 0 {
        return ""
    }
    var gt = xml_find(text, ">", open)
    if gt < 0 {
        return ""
    }
    /* 自闭合 <tag/> */
    if gt > 0 && text.charCodeAt(gt - 1) == '/' {
        return ""
    }
    var close = xml_find(text, "</" + tag + ">", gt)
    if close < 0 {
        return ""
    }
    return xml_text(text.substring(gt + 1, close - gt - 1))
}

export function xml_has(text: string, tag: string): bool {
    return text.indexOf("<" + tag) >= 0
}

/* 去掉全部标签，还原实体，压缩首尾空白 */
export function xml_text(text: string): string {
    var out = ""
    var i = 0
    while i < text.length {
        if text.charCodeAt(i) == '<' {
            var gt = xml_find(text, ">", i)
            if gt < 0 {
                break
            }
            i = gt + 1
        } else {
            out = out + text.substring(i, 1)
            i += 1
        }
    }
    return xml_unescape(out).trim()
}
