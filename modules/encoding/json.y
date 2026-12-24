// ============================================================================
// YI 标准库 —— encoding/json（原 modules/json/json.y，已并入 encoding 包）
//
// 轻量 JSON 支持（无异常、无第三方依赖）：
//   json_escape(s)        转义字符串内容
//   json_quote(s)         加引号并转义
//   json_object(pairs)    由 "键/值" 交替数组构造对象文本
//   json_array(items)     由条目数组构造数组文本
//   json_number(v)        数字文本（int/float64）
//   json_bool(b)          true / false
//   json_get(text, key)   扁平对象里取字段的原始文本（字符串已反转义）
//   json_get_int / json_getStr / json_get_bool
//   json_has(text, key)   扁平对象里是否存在字段
//   json_keys(text)       扁平对象的键列表
//
// 说明：解析器面向"一层对象 + 一维数组"的常见配置场景，不做完整语法树，
// 但正确处理转义、空白、嵌套引号。
//
// 编解码器（Encoder/Decoder）见 codec.y；本文件聚焦"结构化"读写：
// 构造对象/数组文本、按键取值、判断值的类型。
// ============================================================================

import "strconv"

/* 最近一次 json_get_raw 扫描到的值类型：0 = 未找到，1 = 字符串，2 = 原始值 */
export var g_json_lastKind: int = 0

/* 字符串内容转义 */
export function json_escape(s: string): string {
    var out = ""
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
    return out
}

export function json_quote(s: string): string {
    return "\"" + json_escape(s) + "\""
}

export function json_number(v: int): string {
    return (string)v
}

export function json_number_f(v: float64): string {
    return (string)v
}

export function json_bool(b: bool): string {
    if b {
        return "true"
    }
    return "false"
}

/* pairs 形如 ["a", "1", "b", "2"]：键值交替 */
export function json_object(pairs: Vector<string>): string {
    var out = "{"
    var i = 0
    while i + 1 < pairs.length {
        if i > 0 {
            out = out + ","
        }
        out = out + json_quote(pairs[i]) + ":" + pairs[i + 1]
        i += 2
    }
    return out + "}"
}

/* items 为已格式化好的 JSON 片段 */
export function json_array(items: Vector<string>): string {
    var out = "["
    var i = 0
    while i < items.length {
        if i > 0 {
            out = out + ","
        }
        out = out + items[i]
        i += 1
    }
    return out + "]"
}

/* ---------------------------------------------------------------- 解析 */

export function json_skip_space(text: string, i: int): int {
    var k = i
    while k < text.length {
        var c = text.charCodeAt(k)
        if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
            k += 1
        } else {
            break
        }
    }
    return k
}

/* 从 i（指向引号）读取一个 JSON 字符串，返回结束后的下标；内容写入 buf */
export function json_read_string(text: string, i: int, buf: Buffer): int {
    var k = i
    if k < text.length && text.charCodeAt(k) == '"' {
        k += 1
    }
    while k < text.length {
        var c = text.charCodeAt(k)
        if c == '"' {
            return k + 1
        }
        if c == '\\' && k + 1 < text.length {
            var e = text.charCodeAt(k + 1)
            if e == 'n' {
                buf.writeUint8(10)
            } else if e == 'r' {
                buf.writeUint8(13)
            } else if e == 't' {
                buf.writeUint8(9)
            } else {
                buf.writeUint8(e)
            }
            k += 2
        } else {
            buf.writeUint8(c)
            k += 1
        }
    }
    return k
}

/* 读取一段原始值（数字/true/false/null/嵌套对象/数组），返回结束位置；文本写入 buf */
export function json_read_raw(text: string, i: int, buf: Buffer): int {
    var k = i
    if k < text.length {
        var c0 = text.charCodeAt(k)
        if c0 == '{' || c0 == '[' {
            /* 嵌套对象/数组：读到配对的右括号为止（字符串内的括号不计） */
            var depth = 0
            var inStr = false
            while k < text.length {
                var c = text.charCodeAt(k)
                if inStr {
                    if c == '\\' {
                        buf.writeUint8(c)
                        k += 1
                        if k < text.length {
                            buf.writeUint8(text.charCodeAt(k))
                            k += 1
                        }
                        continue
                    }
                    if c == '"' {
                        inStr = false
                    }
                } else {
                    if c == '"' {
                        inStr = true
                    } else if c == '{' || c == '[' {
                        depth += 1
                    } else if c == '}' || c == ']' {
                        depth -= 1
                    }
                }
                buf.writeUint8(c)
                k += 1
                if depth == 0 && !inStr {
                    return k
                }
            }
            return k
        }
    }
    while k < text.length {
        var c = text.charCodeAt(k)
        if c == ',' || c == '}' || c == ']' || c == ' ' || c == '\n' || c == '\r' || c == '\t' {
            break
        }
        buf.writeUint8(c)
        k += 1
    }
    return k
}

/* 在扁平对象里查找键，返回值的原始文本；不存在返回 nil */
export function json_get_raw(text: string, key: string): string {
    g_json_lastKind = 0
    var i = 1
    while i < text.length {
        i = json_skip_space(text, i)
        if i >= text.length {
            return nil
        }
        if text.charCodeAt(i) == '}' {
            return nil
        }
        if text.charCodeAt(i) == ',' {
            i += 1
            continue
        }
        if text.charCodeAt(i) != '"' {
            i += 1
            continue
        }
        var kb = new Buffer()
        i = json_read_string(text, i, kb)
        var name = kb.text()
        i = json_skip_space(text, i)
        if i < text.length && text.charCodeAt(i) == ':' {
            i = json_skip_space(text, i + 1)
        }
        if i < text.length && (text.charCodeAt(i) == '"') {
            var vb = new Buffer()
            i = json_read_string(text, i, vb)
            if name == key {
                g_json_lastKind = 1
                return vb.text()
            }
        } else {
            var rb = new Buffer()
            i = json_read_raw(text, i, rb)
            if name == key {
                g_json_lastKind = 2
                return rb.text()
            }
        }
    }
    return nil
}

export function json_get(text: string, key: string): string {
    var v = json_get_raw(text, key)
    if v == nil {
        return ""
    }
    return v
}

export function json_has(text: string, key: string): bool {
    return json_get_raw(text, key) != nil
}

export function json_get_int(text: string, key: string, fallback: int): int {
    var v = json_get_raw(text, key)
    if v == nil || v.length == 0 {
        return fallback
    }
    if v == "null" {
        return fallback
    }
    return strconv.atoi(v)
}

export function json_get_float(text: string, key: string, fallback: float64): float64 {
    var v = json_get_raw(text, key)
    if v == nil || v.length == 0 || v == "null" {
        return fallback
    }
    return strconv.parse_float(v)
}

export function json_get_bool(text: string, key: string, fallback: bool): bool {
    var v = json_get_raw(text, key)
    /* 缺键时 json_get_raw 返回 nil：必须先判 nil 再按字符串比较，
     * 否则比较指令会去读 nil 的 data 指针（+48）直接崩。 */
    if v == nil {
        return fallback
    }
    if v == "true" {
        return true
    }
    if v == "false" {
        return false
    }
    return fallback
}

/* 扁平对象的全部键 */
export function json_keys(text: string): Vector<string> {
    var out: Vector<string> = []
    var i = 1
    while i < text.length {
        i = json_skip_space(text, i)
        if i >= text.length || text.charCodeAt(i) == '}' {
            break
        }
        if text.charCodeAt(i) == ',' {
            i += 1
            continue
        }
        if text.charCodeAt(i) != '"' {
            i += 1
            continue
        }
        var kb = new Buffer()
        i = json_read_string(text, i, kb)
        out.push(kb.text())
        i = json_skip_space(text, i)
        if i < text.length && text.charCodeAt(i) == ':' {
            i = json_skip_space(text, i + 1)
        }
        if i < text.length && text.charCodeAt(i) == '"' {
            var vb = new Buffer()
            i = json_read_string(text, i, vb)
        } else {
            var rb = new Buffer()
            i = json_read_raw(text, i, rb)
        }
    }
    return out
}

/* 键对应的值是否是 JSON 字符串字面量（"键": "值"）；用于 JSON → YAML 时决定是否加引号 */
export function json_is_string(text: string, key: string): bool {
    json_get_raw(text, key)
    return g_json_lastKind == 1
}

/* ---------------------------------------------------------------- 数组遍历 */

/* 顶层数组的元素原始 token：字符串元素保留引号，其余原样（对象/数组为完整子文本） */
export function json_array_tokens(text: string): Vector<string> {
    var out: Vector<string> = []
    var i = 0
    while i < text.length && text.charCodeAt(i) != '[' {
        i += 1
    }
    if i >= text.length {
        return out
    }
    i += 1
    while i < text.length {
        i = json_skip_space(text, i)
        if i >= text.length {
            break
        }
        var c = text.charCodeAt(i)
        if c == ']' {
            break
        }
        if c == ',' {
            i += 1
            continue
        }
        if c == '"' {
            /* 字符串：连引号一起保留（转义原样） */
            var start = i
            i += 1
            while i < text.length {
                var ch = text.charCodeAt(i)
                if ch == '\\' {
                    i += 2
                    continue
                }
                if ch == '"' {
                    i += 1
                    break
                }
                i += 1
            }
            out.push(text.substring(start, i - start))
        } else {
            var b = new Buffer()
            var start2 = i
            i = json_read_raw(text, i, b)
            out.push(text.substring(start2, i - start2))
        }
    }
    return out
}

/* token 是否是 JSON 字符串字面量（带引号） */
export function json_tok_is_str(tok: string): bool {
    if tok.length > 0 && tok.charCodeAt(0) == '"' {
        return true
    }
    return false
}

/* 去掉字符串 token 的引号并反转义 */
export function json_tok_string(tok: string): string {
    var b = new Buffer()
    json_read_string(tok, 0, b)
    return b.text()
}
