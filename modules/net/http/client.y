// ============================================================================
// YI 标准库 —— net/http 客户端
//
//   var resp = http_get("http://127.0.0.1:8080/hello?name=yi")
//   if resp != nil {
//       print(resp.status, resp.reason)
//       print(resp.header("Content-Type"))
//       print(resp.body)
//   }
//
//   var resp2 = http_post("http://127.0.0.1:8080/echo", "application/json", "{...}")
//   var resp3 = http_request("PUT", url, headers, body)   // headers 可为 nil
//
// class HttpUrl 负责把 "http://host:port/path?query" 拆开（只支持明文 http、
// IPv4 字面量或主机名由平台解析、80 默认端口）。
// class HttpResponse 提供 status / reason / headers / body / ok() / header(name)。
//
// 每个请求发送 Connection: close，正文用 Content-Length 定长，读到对端关闭为止。
// ============================================================================

import "strconv"
/* 子包只带自己目录的文件：TCP 连接（NetStream）在父包 net 里，整包引入 */
import "net"

export class HttpUrl {
    var raw: string = ""
    var scheme: string = "http"
    var host: string = "127.0.0.1"
    var port: int = 80
    var path: string = "/"
    var query: string = ""

    init(rawUrl: string) {
        this.raw = rawUrl
        var s = rawUrl
        var sep = s.indexOf("://")
        if sep > 0 {
            this.scheme = s.substring(0, sep).toLowerCase()
            s = s.substring(sep + 3, s.length - sep - 3)
        }
        var slash = s.indexOf("/")
        var authority = s
        var rest = ""
        if slash >= 0 {
            authority = s.substring(0, slash)
            rest = s.substring(slash, s.length - slash)
        }
        var colon = authority.indexOf(":")
        if colon > 0 {
            this.host = authority.substring(0, colon)
            var pt = authority.substring(colon + 1, authority.length - colon - 1)
            if pt.length > 0 {
                this.port = strconv.atoi(pt)
            }
        } else {
            this.host = authority
        }
        var q = rest.indexOf("?")
        if q >= 0 {
            this.path = rest.substring(0, q)
            this.query = rest.substring(q + 1, rest.length - q - 1)
        } else {
            this.path = rest
        }
        if this.path.length == 0 {
            this.path = "/"
        }
    }

    /* 请求行里的目标：path[?query] */
    target(): string {
        if this.query.length == 0 {
            return this.path
        }
        return this.path + "?" + this.query
    }

    /* Host 头（默认端口省略） */
    hostHeader(): string {
        if this.port == 80 {
            return this.host
        }
        return this.host + ":" + (string)this.port
    }
}

export class HttpResponse {
    var status: int = 0
    var reason: string = ""
    var headers: HttpHeaders
    var body: string = ""

    init() {
        this.headers = new HttpHeaders()
    }

    ok(): bool {
        return this.status >= 200 && this.status < 300
    }

    header(name: string): string {
        return this.headers.get(name)
    }

    text(): string {
        return this.body
    }
}

/* 解析响应文本（状态行 + 头部 + 正文） */
export function http_parse_response(text: string): HttpResponse {
    var r = new HttpResponse()
    var at = text.indexOf("\r\n")
    if at < 0 {
        return r
    }
    var first = text.substring(0, at)
    var sp = first.indexOf(" ")
    if sp > 0 {
        var rest = first.substring(sp + 1, first.length - sp - 1)
        var sp2 = rest.indexOf(" ")
        if sp2 > 0 {
            r.status = strconv.atoi(rest.substring(0, sp2))
            r.reason = rest.substring(sp2 + 1, rest.length - sp2 - 1)
        } else {
            r.status = strconv.atoi(rest)
        }
    }
    var bodyAt = text.indexOf("\r\n\r\n")
    if bodyAt < 0 {
        r.headers = HttpHeaders.parse(text.substring(at + 2, text.length - at - 2))
        return r
    }
    r.headers = HttpHeaders.parse(text.substring(at + 2, bodyAt - at - 2))
    r.body = text.substring(bodyAt + 4, text.length - bodyAt - 4)
    return r
}

/* 发一个请求（异步）；连接失败返回 nil。headers 可为 nil */
export async function http_request(method: string, url: string, headers: HttpHeaders, body: string): HttpResponse {
    return http_request_sync(method, url, headers, body)
}

/* 发一个请求（同步）；连接失败返回 nil */
export function http_request_sync(method: string, url: string, headers: HttpHeaders, body: string): HttpResponse {
    var u = new HttpUrl(url)
    var st = tcp_connect_sync(u.host, u.port)
    if st == nil {
        return nil
    }
    var len = body.length
    var req = method + " " + u.target() + " HTTP/1.1\r\n"
    req = req + "Host: " + u.hostHeader() + "\r\n"
    req = req + "User-Agent: yi-http/1.0\r\n"
    if headers != nil {
        req = req + headers.text()
    }
    if headers == nil || !headers.has("Content-Length") {
        req = req + "Content-Length: " + (string)len + "\r\n"
    }
    req = req + "Connection: close\r\n\r\n"
    if len > 0 {
        req = req + body
    }
    net_stream_write_text(st, req)
    var text = net_stream_read_text(st, 4096)
    st.close()
    return http_parse_response(text)
}

export async function http_get(url: string): HttpResponse {
    return http_get_sync(url)
}

export function http_get_sync(url: string): HttpResponse {
    return http_request_sync("GET", url, nil, "")
}

export async function http_getWith(url: string, headers: HttpHeaders): HttpResponse {
    return http_get_with_sync(url, headers)
}

export function http_get_with_sync(url: string, headers: HttpHeaders): HttpResponse {
    return http_request_sync("GET", url, headers, "")
}

export async function http_post(url: string, contentType: string, body: string): HttpResponse {
    return http_post_sync(url, contentType, body)
}

export function http_post_sync(url: string, contentType: string, body: string): HttpResponse {
    var h = new HttpHeaders()
    h.add("Content-Type", contentType)
    return http_request_sync("POST", url, h, body)
}
