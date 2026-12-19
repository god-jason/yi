// ============================================================================
// YI 标准库 —— net/http（公共部分）
//
// HTTP/1.1 的最小实现：请求/响应头部容器、状态码短语、URL 百分号编解码、
// 查询串取值、定长正文读取。客户端见 client.y，服务器见 server.y。
//
// 约定：只支持明文 http、IPv4 字面量/localhost、Content-Length 定长正文，
//       每个连接处理一个请求后关闭（Connection: close）。
// ============================================================================

export class HttpHeaders {
    var names: Array<string>
    var values: Array<string>

    init() {
        this.names = []
        this.values = []
    }

    add(name: string, value: string): void {
        this.names.add(name)
        this.values.add(value)
    }

    /* 大小写不敏感取名，缺省返回 "" */
    get(name: string): string {
        var want = name.toLowerCase()
        var i = 0
        while i < this.names.length {
            if this.names[i].toLowerCase() == want {
                return this.values[i]
            }
            i += 1
        }
        return ""
    }

    has(name: string): bool {
        var want = name.toLowerCase()
        var i = 0
        while i < this.names.length {
            if this.names[i].toLowerCase() == want {
                return true
            }
            i += 1
        }
        return false
    }

    count(): int {
        return this.names.length
    }

    nameAt(i: int): string {
        return this.names[i]
    }

    valueAt(i: int): string {
        return this.values[i]
    }

    /* 头部行文本（每行 "Name: value\r\n"）→ 结构化；重复名都会保留 */
    static parse(text: string): HttpHeaders {
        var h = new HttpHeaders()
        var lines = text.split("\r\n")
        for ln in lines {
            var colon = ln.indexOf(":")
            if colon <= 0 {
                continue
            }
            var nm = ln.substring(0, colon).trim()
            var vv = ln.substring(colon + 1, ln.length - colon - 1).trim()
            if nm.length == 0 {
                continue
            }
            h.add(nm, vv)
        }
        return h
    }

    /* 序列化为头部行文本 */
    text(): string {
        var out = ""
        var i = 0
        while i < this.names.length {
            out = out + this.names[i] + ": " + this.values[i] + "\r\n"
            i += 1
        }
        return out
    }
}

/* 状态码 → 原因短语 */
export function http_reason(status: int): string {
    if status == 200 {
        return "OK"
    }
    if status == 201 {
        return "Created"
    }
    if status == 204 {
        return "No Content"
    }
    if status == 301 {
        return "Moved Permanently"
    }
    if status == 302 {
        return "Found"
    }
    if status == 304 {
        return "Not Modified"
    }
    if status == 400 {
        return "Bad Request"
    }
    if status == 401 {
        return "Unauthorized"
    }
    if status == 403 {
        return "Forbidden"
    }
    if status == 404 {
        return "Not Found"
    }
    if status == 405 {
        return "Method Not Allowed"
    }
    if status == 500 {
        return "Internal Server Error"
    }
    if status == 501 {
        return "Not Implemented"
    }
    if status == 503 {
        return "Service Unavailable"
    }
    return "Unknown"
}

export function http_hexDigit(c: int): int {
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

/* %XX 解码（'+' 视作空格） */
export function http_urlDecode(s: string): string {
    var out = new Buffer()
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        if c == 37 && i + 2 < s.length {
            var hi = http_hexDigit(s.charCodeAt(i + 1))
            var lo = http_hexDigit(s.charCodeAt(i + 2))
            if hi >= 0 && lo >= 0 {
                out.writeUint8(hi * 16 + lo)
                i += 3
                continue
            }
        }
        if c == 43 {
            out.writeUint8(32)
        } else {
            out.writeUint8(c & 255)
        }
        i += 1
    }
    return out.textAt(0, out.length())
}

/* 只转义非保留字符之外的部分（够用即可） */
export function http_urlEncode(s: string): string {
    var hex = "0123456789ABCDEF"
    var out = ""
    var i = 0
    while i < s.length {
        var c = s.charCodeAt(i)
        var keep = false
        if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) {
            keep = true
        }
        if c == 45 || c == 46 || c == 95 || c == 126 {
            keep = true
        }
        if keep {
            out = out + s.charAt(i)
        } else {
            out = out + "%" + hex.charAt((c >> 4) & 15) + hex.charAt(c & 15)
        }
        i += 1
    }
    return out
}

/* 查询串 "a=1&b=2" 里取 name 的值（已解码），缺省 "" */
export function http_queryGet(query: string, name: string): string {
    if query.length == 0 {
        return ""
    }
    var parts = query.split("&")
    for part in parts {
        var eq = part.indexOf("=")
        if eq < 0 {
            if http_urlDecode(part) == name {
                return ""
            }
        } else {
            var k = http_urlDecode(part.substring(0, eq))
            if k == name {
                return http_urlDecode(part.substring(eq + 1, part.length - eq - 1))
            }
        }
    }
    return ""
}
