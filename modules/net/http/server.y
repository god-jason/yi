// ============================================================================
// YI 标准库 —— net/http 服务器
//
//   class Router {
//       handle(req: HttpRequest): HttpResponse {
//           if req.path == "/hello" {
//               return http_text(200, "你好，" + req.param("name"))
//           }
//           return http_text(404, "not found")
//       }
//   }
//
//   var srv = new HttpServer(0, 8)        // 0 = 系统分配端口
//   var port = srv.port()
//   ... 另一个线程跑 srv.serve(new Router(), 2)，主线程用 http_get 访问 ...
//   srv.close()
//
// 处理器用接口 HttpHandler（结构匹配：任何带 handle(HttpRequest): HttpResponse
// 的类都能直接传进来）。
//
// serve(handler, maxRequests)：逐个 accept → 解析 → 调用 handler → 写响应 → 关闭连接。
// maxRequests <= 0 表示一直服务到 close/accept 失败。
// 只支持 Content-Length 定长正文（不解析分块），每个连接一个请求。
// ============================================================================

/* 子包只带自己目录的文件：TCP 连接（NetStream）在父包 net 里，整包引入 */
import "net"

/* HTTP 请求处理器：实现 handle 即可 */
export interface HttpHandler {
    handle(req: HttpRequest): HttpResponse
}

export class HttpRequest {
    var method: string = ""
    var path: string = ""
    var query: string = ""
    var version: string = "HTTP/1.1"
    var headers: HttpHeaders
    var body: string = ""

    init() {
        this.headers = new HttpHeaders()
    }

    header(name: string): string {
        return this.headers.get(name)
    }

    /* 查询串参数（已做 %XX 解码） */
    param(name: string): string {
        return http_query_get(this.query, name)
    }

    text(): string {
        return this.body
    }
}

export class HttpServer {
    var listener: TcpListener
    var closed: bool = false

    init(port: int, backlog: int) {
        this.listener = new TcpListener(port, backlog)
    }

    static bind(port: int): HttpServer {
        return new HttpServer(port, 8)
    }

    isOpen(): bool {
        if this.closed || this.listener == nil {
            return false
        }
        return this.listener.isOpen()
    }

    /* 实际监听端口 */
    port(): int {
        if this.listener == nil {
            return 0
        }
        return this.listener.port()
    }

    /* 服务 maxRequests 个请求（<=0 表示不限），返回实际处理数 */
    serve(handler: HttpHandler, maxRequests: int): int {
        if !this.isOpen() {
            return 0
        }
        var count = 0
        while maxRequests <= 0 || count < maxRequests {
            var st = this.listener.acceptSync()
            if st == nil {
                break
            }
            this.dispatch(st, handler)
            st.close()
            count += 1
        }
        return count
    }

    dispatch(st: NetStream, handler: HttpHandler): void {
        var req = http_read_request(st)
        var resp: HttpResponse = nil
        if req == nil {
            resp = http_text(400, "Bad Request")
        } else {
            if handler != nil {
                resp = handler.handle(req)
            }
        }
        if resp == nil {
            resp = http_text(500, "Internal Server Error")
        }
        http_send_response(st, resp)
    }

    close(): void {
        if this.closed {
            return
        }
        this.closed = true
        if this.listener != nil {
            this.listener.close()
        }
    }
}

/* 从流里读一个请求；连接已断/格式不对返回 nil */
export function http_read_request(st: NetStream): HttpRequest {
    var line = net_stream_read_line(st)
    if line.length == 0 {
        return nil
    }
    var sp = line.indexOf(" ")
    if sp <= 0 {
        return nil
    }
    var req = new HttpRequest()
    req.method = line.substring(0, sp)
    var rest = line.substring(sp + 1, line.length - sp - 1)
    var sp2 = rest.indexOf(" ")
    var target = rest
    if sp2 > 0 {
        target = rest.substring(0, sp2)
        req.version = rest.substring(sp2 + 1, rest.length - sp2 - 1)
    }
    var q = target.indexOf("?")
    if q >= 0 {
        req.path = target.substring(0, q)
        req.query = target.substring(q + 1, target.length - q - 1)
    } else {
        req.path = target
    }
    var headText = ""
    var ln = net_stream_read_line(st)
    while ln.length > 0 {
        headText = headText + ln + "\r\n"
        ln = net_stream_read_line(st)
    }
    req.headers = HttpHeaders.parse(headText)
    var cl = req.headers.get("Content-Length")
    if cl.length > 0 {
        req.body = net_stream_read_exact(st, strconv.atoi(cl))
    }
    return req
}

/* 写响应（自动补 Content-Type / Content-Length，末尾关闭连接） */
export function http_send_response(st: NetStream, resp: HttpResponse): void {
    var head = "HTTP/1.1 " + (string)resp.status + " " + http_reason(resp.status) + "\r\n"
    if !resp.headers.has("Content-Type") {
        head = head + "Content-Type: text/plain; charset=utf-8\r\n"
    }
    if !resp.headers.has("Content-Length") {
        head = head + "Content-Length: " + (string)resp.body.length + "\r\n"
    }
    head = head + resp.headers.text()
    head = head + "Connection: close\r\n\r\n"
    net_stream_write_text(st, head + resp.body)
}

/* 构造响应 */
export function http_response(status: int, contentType: string, body: string): HttpResponse {
    var r = new HttpResponse()
    r.status = status
    r.reason = http_reason(status)
    r.body = body
    if contentType.length > 0 {
        r.headers.add("Content-Type", contentType)
    }
    return r
}

export function http_text(status: int, body: string): HttpResponse {
    return http_response(status, "text/plain; charset=utf-8", body)
}

export function http_json(status: int, body: string): HttpResponse {
    return http_response(status, "application/json; charset=utf-8", body)
}
