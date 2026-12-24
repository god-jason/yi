// ============================================================================
// YI 标准库 —— encoding/yaml
//
// 扁平 YAML（配置场景的实用子集）：`key: value` 行、`#` 注释、双/单引号、
// 以及 `|` 块标量（缩进块）。
//
//   yaml_get / yaml_has / yaml_get_int / yaml_get_float / yaml_get_bool
//   yaml_keys / yaml_object(pairs)
//   yaml_from_json(jsonText)   JSON 对象 → YAML 文本
//   json_from_yaml(yamlText)   YAML 文本 → JSON 对象文本
//
// 完整 YAML 规范（锚点、合并键、流式集合、多文档等）不在本实现范围内。
// ============================================================================

import "strconv"

/* 去掉左空白 */
export function yaml_trim_left(s: string): string {
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c != ' ' && c != '\t' {
            break
        }
        i += 1
    }
    if i >= s.length {
        return ""
    }
    return s.substring(i, s.length - i)
}

/* 去掉右空白（不含换行，行已按 \n 切开） */
export function yaml_trim_right(s: string): string {
    var b = s.length
    while b > 0 {
        var c = s.charCodeAt(b - 1)
        if c != ' ' && c != '\t' && c != '\n' {
            break
        }
        b -= 1
    }
    if b <= 0 {
        return ""
    }
    return s.substring(0, b)
}

export function yaml_lines(text: string): Vector<string> {
    return text.split("\n")
}

/* 行是否是注释或空行 */
export function yaml_is_blank(line: string): bool {
    var t = yaml_trim_left(line)
    if t.length == 0 {
        return true
    }
    if t.charCodeAt(0) == '#' {
        return true
    }
    return false
}

/* 拆 "key: value"：返回冒号下标（-1 表示不是键值行）；冒号后必须是空白或行尾 */
export function yaml_colon(line: string): int {
    var t = yaml_trim_left(line)
    var i = 0
    while i < t.length {
        var c = t.charCodeAt(i)
        if c == ':' {
            if i + 1 >= t.length {
                return i
            }
            var n = t.charCodeAt(i + 1)
            if n == ' ' || n == '\t' {
                return i
            }
        }
        i += 1
    }
    return -1
}

export function yaml_line_key(line: string): string {
    var t = yaml_trim_left(line)
    var i = yaml_colon(t)
    if i < 0 {
        return ""
    }
    return yaml_trim_right(t.substring(0, i))
}

/* 取键对应值的行内文本（不含块标量的后续行）；两侧空白都去掉 */
export function yaml_line_value(line: string): string {
    var t = yaml_trim_left(line)
    var i = yaml_colon(t)
    if i < 0 {
        return ""
    }
    return yaml_trim_right(yaml_trim_left(t.substring(i + 1, t.length - i - 1)))
}

/* 键对应的文本值：处理 | 块标量与引号 */
export function yaml_get(text: string, key: string): string {
    var ls = yaml_lines(text)
    var i = 0
    while i < ls.length {
        var ln = ls[i]
        if yaml_is_blank(ln) {
            i += 1
            continue
        }
        if yaml_line_key(ln) == key {
            var v = yaml_line_value(ln)
            if v == "|" || v == "|-" {
                /* 块标量：收集后续缩进行 */
                var out = ""
                var j = i + 1
                var first = true
                while j < ls.length {
                    var raw = ls[j]
                    if raw.length == 0 {
                        out = out + "\n"
                        j += 1
                        continue
                    }
                    if raw.charCodeAt(0) != ' ' && raw.charCodeAt(0) != '\t' {
                        break
                    }
                    var body = raw
                    if body.startsWith("  ") {
                        body = body.substring(2, body.length - 2)
                    } else if body.charCodeAt(0) == '\t' {
                        body = body.substring(1, body.length - 1)
                    }
                    if !first {
                        out = out + "\n"
                    }
                    out = out + body
                    first = false
                    j += 1
                }
                return out
            }
            var codec = new YamlScalarCodec()
            return codec.decode(v)
        }
        i += 1
    }
    return ""
}

export function yaml_has(text: string, key: string): bool {
    var ls = yaml_lines(text)
    var i = 0
    while i < ls.length {
        if !yaml_is_blank(ls[i]) && yaml_line_key(ls[i]) == key {
            return true
        }
        i += 1
    }
    return false
}

export function yaml_keys(text: string): Vector<string> {
    var out: Vector<string> = []
    var ls = yaml_lines(text)
    var i = 0
    while i < ls.length {
        var ln = ls[i]
        if !yaml_is_blank(ln) {
            var k = yaml_line_key(ln)
            if k.length > 0 {
                out.push(k)
            }
        }
        i += 1
    }
    return out
}

export function yaml_get_int(text: string, key: string, fallback: int): int {
    if !yaml_has(text, key) {
        return fallback
    }
    var v = yaml_get(text, key)
    if v.length == 0 {
        return fallback
    }
    return strconv.atoi(v)
}

export function yaml_get_float(text: string, key: string, fallback: float64): float64 {
    if !yaml_has(text, key) {
        return fallback
    }
    var v = yaml_get(text, key)
    if v.length == 0 {
        return fallback
    }
    return strconv.parse_float(v)
}

export function yaml_get_bool(text: string, key: string, fallback: bool): bool {
    if !yaml_has(text, key) {
        return fallback
    }
    var v = yaml_get(text, key)
    if v == "true" || v == "yes" || v == "on" {
        return true
    }
    if v == "false" || v == "no" || v == "off" {
        return false
    }
    return fallback
}

/* pairs 形如 ["host", "localhost", "port", "8080"]，值原样输出 */
export function yaml_object(pairs: Vector<string>): string {
    var out = ""
    var i = 0
    while i + 1 < pairs.length {
        if i > 0 {
            out = out + "\n"
        }
        out = out + pairs[i] + ": " + pairs[i + 1]
        i += 2
    }
    return out + "\n"
}

/* ------------------------------------------------------------ JSON ↔ YAML */

/* 值是否是“裸”标量（数字/布尔/null）：是则 YAML 里不加引号。
 * 数字要形如 -1、3.14、1e5 —— 多个小数点（如版本号 127.0.0.1）不算。 */
export function yaml_is_bare_scalar(v: string): bool {
    if v == "true" || v == "false" || v == "null" {
        return true
    }
    if v.length == 0 {
        return false
    }
    var digits = 0
    var dots = 0
    var i = 0
    while i < v.length {
        var c = v.charCodeAt(i)
        if c >= '0' && c <= '9' {
            digits += 1
        } else if c == '.' {
            dots += 1
            if dots > 1 {
                return false
            }
        } else if c == '-' || c == '+' {
            if i != 0 {
                return false
            }
        } else if c == 'e' || c == 'E' {
            if digits == 0 {
                return false
            }
        } else {
            return false
        }
        i += 1
    }
    return digits > 0
}

/* 扁平 JSON 对象 → YAML 文本（键顺序保持出现顺序） */
export function yaml_from_json(jsonText: string): string {
    var keys = json_keys(jsonText)
    var out = ""
    var i = 0
    while i < keys.length {
        var k = keys[i]
        var raw = json_get_raw(jsonText, k)
        var wasString = json_is_string(jsonText, k)
        var v = raw
        if wasString {
            var codec = new YamlScalarCodec()
            v = codec.encode(raw)
        } else if v == nil {
            v = "null"
        }
        if i > 0 {
            out = out + "\n"
        }
        out = out + k + ": " + v
        i += 1
    }
    if out.length > 0 {
        out = out + "\n"
    }
    return out
}

/* 扁平 YAML → JSON 对象文本；裸标量按类型输出，其余按字符串加引号 */
export function json_from_yaml(yamlText: string): string {
    var keys = yaml_keys(yamlText)
    var pairs: Vector<string> = []
    var i = 0
    while i < keys.length {
        var k = keys[i]
        var v = yaml_get(yamlText, k)
        var multi = false
        var j = 0
        while j < v.length {
            if v.charCodeAt(j) == '\n' {
                multi = true
            }
            j += 1
        }
        pairs.push(k)
        if !multi && yaml_is_bare_scalar(v) {
            pairs.push(v)
        } else {
            pairs.push(json_quote(v))
        }
        i += 1
    }
    return json_object(pairs)
}
