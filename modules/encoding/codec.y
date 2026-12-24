// ============================================================================
// YI 标准库 —— encoding/codec
//
// 统一的**编解码器**抽象（文本 ↔ 文本）：
//
//   interface Encoder { name(): string   encode(text: string): string }
//   interface Decoder { name(): string   decode(text: string): string }
//
// 具体实现（结构匹配，无需显式 implements）：
//   RawCodec         恒等（"raw" 或空名字：原样直通）
//   Base64Codec      文本 ↔ Base64 文本（可逆，任意字节）
//   JsonStringCodec  文本 ↔ JSON 字符串字面量（引号 + 转义，含 \uXXXX）
//   YamlScalarCodec  文本 ↔ YAML 标量（必要时加引号，多行用 | 块）
//
// 注册表与转码：
//   formats()                已注册的格式名
//   encoder_for(name) / decoder_for(name)
//   transcode(from, to, text)   例如 base64 → raw、json → yaml
//
// 结构化（对象/数组）的 JSON / YAML / XML 工具分别在 json.y / yaml.y / xml.y。
// ============================================================================

/* Base64 编解码在 crypto 包（base64.y）：整包引入 */
import "crypto"

export interface Encoder {
    name(): string
    encode(text: string): string
}

export interface Decoder {
    name(): string
    decode(text: string): string
}

/* ------------------------------------------------------------ 工具 */

/* 追加一个 Unicode 码点的 UTF-8 编码 */
export class RawCodec {
    name(): string {
        return "raw"
    }

    encode(text: string): string {
        return text
    }

    decode(text: string): string {
        return text
    }
}

/* ------------------------------------------------------------ Base64 */

export class Base64Codec {
    name(): string {
        return "base64"
    }

    encode(text: string): string {
        return crypto.base64_encode(text)
    }

    decode(text: string): string {
        return crypto.base64_decode(text)
    }
}

/* ------------------------------------------------------------ JSON 字符串 */

export class JsonStringCodec {
    name(): string {
        return "json"
    }

    /* 文本 → JSON 字符串字面量（含引号） */
    encode(text: string): string {
        return json_quote(text)
    }

    /* JSON 字符串字面量 → 文本；非字符串输入按原样（去首尾空白）返回 */
    decode(text: string): string {
        var s = trim_text(text)
        var out = new Buffer()
        var i = 0
        var n = s.length
        if n > 0 && s.charCodeAt(0) == '"' {
            i = 1
            while i < n {
                var c = s.charCodeAt(i)
                if c == '"' {
                    break
                }
                if c == '\\' && i + 1 < n {
                    var e = s.charCodeAt(i + 1)
                    if e == 'n' {
                        out.writeUint8(10)
                        i += 2
                    } else if e == 'r' {
                        out.writeUint8(13)
                        i += 2
                    } else if e == 't' {
                        out.writeUint8(9)
                        i += 2
                    } else if e == 'u' && i + 5 < n {
                        var cp = 0
                        var k = i + 2
                        while k < i + 6 {
                            var h = hex_val(s.charCodeAt(k))
                            if h < '\0' {
                                h = 0
                            }
                            cp = cp * 16 + h
                            k += 1
                        }
                        write_utf8(out, cp)
                        i += 6
                    } else {
                        out.writeUint8(e)
                        i += 2
                    }
                } else {
                    out.writeUint8(c)
                    i += 1
                }
            }
            return out.text()
        }
        return s
    }
}

/* ------------------------------------------------------------ YAML 标量 */

export class YamlScalarCodec {
    name(): string {
        return "yaml"
    }

    /* 文本 → YAML 标量：多行用 | 块，单行按需加双引号 */
    encode(text: string): string {
        var i = 0
        var multi = false
        while i < text.length {
            if text.charCodeAt(i) == '\n' {
                multi = true
            }
            i += 1
        }
        if multi {
            var out = "|\n"
            var lines = text.split("\n")
            var j = 0
            while j < lines.length {
                if lines[j].length > 0 {
                    out = out + "  " + lines[j] + "\n"
                } else {
                    out = out + "\n"
                }
                j += 1
            }
            return out
        }
        if text.length == 0 {
            return "\"\""
        }
        var needQuote = false
        /* 看起来像数字/布尔的字符串必须加引号，否则读回来会丢类型 */
        if yaml_is_bare_scalar(text) {
            needQuote = true
        }
        var c0 = text.charCodeAt(0)
        if c0 == ' ' || c0 == '\t' || c0 == '#' || c0 == ':' || c0 == '"' || c0 == '\'' ||
           c0 == '|' || c0 == '>' || c0 == '-' || c0 == '[' || c0 == '{' {
            needQuote = true
        }
        if text.charAt(text.length - 1) == " " {
            needQuote = true
        }
        var k = 0
        while k < text.length {
            var c = text.charCodeAt(k)
            if c == ':' || c == '#' || c == '"' || c == '\\' || c == '\n' {
                needQuote = true
            }
            k += 1
        }
        if !needQuote {
            return text
        }
        /* 加双引号并转义 */
        var buf = new Buffer()
        buf.writeUint8(34)
        k = 0
        while k < text.length {
            var ch = text.charCodeAt(k)
            if ch == '"' || ch == '\\' {
                buf.writeUint8(92)
            }
            buf.writeUint8(ch)
            k += 1
        }
        buf.writeUint8(34)
        return buf.text()
    }

    /* YAML 标量 → 文本：解开 | 块（去两空格缩进）或双引号 */
    decode(text: string): string {
        var s = text
        /* 去掉行尾换行，便于判断块标量 */
        while s.length > 0 && s.charCodeAt(s.length - 1) == '\n' {
            s = s.substring(0, s.length - 1)
        }
        if s.length >= 1 && s.charCodeAt(0) == '|' {
            var lines = s.split("\n")
            var out = ""
            var i = 1
            while i < lines.length {
                var ln = lines[i]
                if ln.startsWith("  ") {
                    ln = ln.substring(2, ln.length - 2)
                }
                out = out + ln
                if i + 1 < lines.length {
                    out = out + "\n"
                }
                i += 1
            }
            return out
        }
        var t = trim_text(s)
        if t.length >= 2 && t.charCodeAt(0) == '"' && t.charCodeAt(t.length - 1) == '"' {
            var buf = new Buffer()
            var k = 1
            while k < t.length - 1 {
                var c = t.charCodeAt(k)
                if c == '\\' && k + 1 < t.length - 1 {
                    buf.writeUint8(t.charCodeAt(k + 1))
                    k += 2
                } else {
                    buf.writeUint8(c)
                    k += 1
                }
            }
            return buf.text()
        }
        if t.length >= 2 && t.charCodeAt(0) == '\'' && t.charCodeAt(t.length - 1) == '\'' {
            return t.substring(1, t.length - 2)
        }
        return t
    }
}

/* ------------------------------------------------------------ 注册表 */

export function formats(): Vector<string> {
    var out: Vector<string> = []
    out.push("raw")
    out.push("base64")
    out.push("json")
    out.push("yaml")
    return out
}

/* 按名字取编码器；未知名字返回 nil */
export function encoder_for(name: string): Encoder {
    if name == "" || name == "raw" {
        return new RawCodec()
    }
    if name == "base64" {
        return new Base64Codec()
    }
    if name == "json" {
        return new JsonStringCodec()
    }
    if name == "yaml" {
        return new YamlScalarCodec()
    }
    return nil
}

/* 按名字取解码器；未知名字返回 nil */
export function decoder_for(name: string): Decoder {
    if name == "" || name == "raw" {
        return new RawCodec()
    }
    if name == "base64" {
        return new Base64Codec()
    }
    if name == "json" {
        return new JsonStringCodec()
    }
    if name == "yaml" {
        return new YamlScalarCodec()
    }
    return nil
}

/* 转码：先按 from 解码，再按 to 编码（"" / "raw" 表示原样） */
export function transcode(from: string, to: string, text: string): string {
    var mid = text
    var dec = decoder_for(from)
    if dec != nil {
        mid = dec.decode(text)
    }
    var enc = encoder_for(to)
    if enc == nil {
        return mid
    }
    return enc.encode(mid)
}
