// ============================================================================
// YI 标准库 —— encoding/encoding
//
// 统一的**编解码器**抽象（文本 ↔ 文本）：
//
//   interface Encoder { name(): string   encode(text: string): string }
//   interface Decoder { name(): string   decode(text: string): string }
//
// 具体实现（结构匹配，无需显式 implements）：
//   Base64Codec      文本 ↔ Base64 文本（可逆，任意字节）
//   JsonStringCodec  文本 ↔ JSON 字符串字面量（引号 + 转义，含 \uXXXX）
//   YamlScalarCodec  文本 ↔ YAML 标量（必要时加引号，多行用 | 块）
//   RawCodec         恒等（"raw" 或空名字：原样直通）
//
// 注册表与转码：
//   encoding_encoder(name) / encoding_decoder(name)
//   encoding_transcode(from, to, text)   例如 base64 → raw、json → yaml
//   encoding_formats()                   已注册的格式名
//
// 结构化（对象/数组）的 JSON 与 YAML 工具分别在 json.y / yaml.y 中。
// ============================================================================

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
export function encoding_utf8(buf: Buffer, cp: int): void {
    if cp < 128 {
        buf.writeUint8(cp)
    } else if cp < 2048 {
        buf.writeUint8(192 + (cp >> 6))
        buf.writeUint8(128 + (cp & 63))
    } else if cp < 65536 {
        buf.writeUint8(224 + (cp >> 12))
        buf.writeUint8(128 + ((cp >> 6) & 63))
        buf.writeUint8(128 + (cp & 63))
    } else {
        buf.writeUint8(240 + (cp >> 18))
        buf.writeUint8(128 + ((cp >> 12) & 63))
        buf.writeUint8(128 + ((cp >> 6) & 63))
        buf.writeUint8(128 + (cp & 63))
    }
}

export function encoding_hexVal(c: int): int {
    if c >= 48 && c <= 57 {
        return c - 48
    }
    if c >= 97 && c <= 102 {
        return c - 87
    }
    if c >= 65 && c <= 70 {
        return c - 55
    }
    return -1
}

/* 去掉首尾空白（空格/制表/回车/换行） */
export function encoding_trim(s: string): string {
    var a = 0
    var b = s.length
    while a < b {
        var c = s.charCodeAt(a)
        if c == 32 || c == 9 || c == 13 || c == 10 {
            a += 1
        } else {
            break
        }
    }
    while b > a {
        var c2 = s.charCodeAt(b - 1)
        if c2 == 32 || c2 == 9 || c2 == 13 || c2 == 10 {
            b -= 1
        } else {
            break
        }
    }
    if b <= a {
        return ""
    }
    return s.substring(a, b - a)
}

/* ------------------------------------------------------------ 恒等编解码 */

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
        return base64_encode(text)
    }

    decode(text: string): string {
        return base64_decode(text)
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
        var s = encoding_trim(text)
        var out = new Buffer()
        var i = 0
        var n = s.length
        if n > 0 && s.charCodeAt(0) == 34 {
            i = 1
            while i < n {
                var c = s.charCodeAt(i)
                if c == 34 {
                    break
                }
                if c == 92 && i + 1 < n {
                    var e = s.charCodeAt(i + 1)
                    if e == 110 {
                        out.writeUint8(10)
                        i += 2
                    } else if e == 114 {
                        out.writeUint8(13)
                        i += 2
                    } else if e == 116 {
                        out.writeUint8(9)
                        i += 2
                    } else if e == 117 && i + 5 < n {
                        var cp = 0
                        var k = i + 2
                        while k < i + 6 {
                            var h = encoding_hexVal(s.charCodeAt(k))
                            if h < 0 {
                                h = 0
                            }
                            cp = cp * 16 + h
                            k += 1
                        }
                        encoding_utf8(out, cp)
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
            if text.charCodeAt(i) == 10 {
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
        if yaml_isBareScalar(text) {
            needQuote = true
        }
        var c0 = text.charCodeAt(0)
        if c0 == 32 || c0 == 9 || c0 == 35 || c0 == 58 || c0 == 34 || c0 == 39 ||
           c0 == 124 || c0 == 62 || c0 == 45 || c0 == 91 || c0 == 123 {
            needQuote = true
        }
        if text.charAt(text.length - 1) == " " {
            needQuote = true
        }
        var k = 0
        while k < text.length {
            var c = text.charCodeAt(k)
            if c == 58 || c == 35 || c == 34 || c == 92 || c == 10 {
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
            if ch == 34 || ch == 92 {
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
        while s.length > 0 && s.charCodeAt(s.length - 1) == 10 {
            s = s.substring(0, s.length - 1)
        }
        if s.length >= 1 && s.charCodeAt(0) == 124 {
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
        var t = encoding_trim(s)
        if t.length >= 2 && t.charCodeAt(0) == 34 && t.charCodeAt(t.length - 1) == 34 {
            var buf = new Buffer()
            var k = 1
            while k < t.length - 1 {
                var c = t.charCodeAt(k)
                if c == 92 && k + 1 < t.length - 1 {
                    buf.writeUint8(t.charCodeAt(k + 1))
                    k += 2
                } else {
                    buf.writeUint8(c)
                    k += 1
                }
            }
            return buf.text()
        }
        if t.length >= 2 && t.charCodeAt(0) == 39 && t.charCodeAt(t.length - 1) == 39 {
            return t.substring(1, t.length - 2)
        }
        return t
    }
}

/* ------------------------------------------------------------ 注册表 */

export function encoding_formats(): Vector<string> {
    var out: Vector<string> = []
    out.add("raw")
    out.add("base64")
    out.add("json")
    out.add("yaml")
    return out
}

/* 按名字取编码器；未知名字返回 nil */
export function encoding_encoder(name: string): Encoder {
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
export function encoding_decoder(name: string): Decoder {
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
export function encoding_transcode(from: string, to: string, text: string): string {
    var mid = text
    var dec = encoding_decoder(from)
    if dec != nil {
        mid = dec.decode(text)
    }
    var enc = encoding_encoder(to)
    if enc == nil {
        return mid
    }
    return enc.encode(mid)
}
