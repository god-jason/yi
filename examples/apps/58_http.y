// 58 HTTP 客户端 + 服务器：线程里跑 serve，主线程 GET/POST 访问


import "net"
import "thread"

var g_srv: net.HttpServer

/* 请求处理器：实现 handle 即可（结构匹配 HttpHandler 接口） */
class Router {
    handle(req: net.HttpRequest): net.HttpResponse {
        if req.path == "/hello" {
            return net.http_text(200, "hello " + req.param("name"))
        }
        if req.path == "/echo" {
            var resp = net.http_json(201, req.body)
            resp.headers.add("X-Method", req.method)
            return resp
        }
        return net.http_text(404, "not found")
    }
}

function serverLoop(): void {
    g_srv.serve(new Router(), 3)
}

/* 异步 IO 演示：main 本身是 async，用 await 等待请求完成 */
async function main(): void {
    g_srv = new net.HttpServer(0, 4)
    print("server open " + (string)g_srv.isOpen())
    var base = "http://127.0.0.1:" + (string)g_srv.port()
    var th = thread.Thread.start(function(): void { serverLoop() })

    var r1 = await net.http_get(base + "/hello?name=yi")
    print("GET " + (string)r1.status + " " + r1.reason)
    print("GET body " + r1.body)
    print("GET type " + r1.header("Content-Type"))

    var r2 = await net.http_post(base + "/echo", "application/json", "{\"k\":1}")
    print("POST " + (string)r2.status + " " + r2.reason)
    print("POST body " + r2.body)
    print("POST method " + r2.header("X-Method"))
    print("POST ok " + (string)r2.ok())

    var r3 = await net.http_get(base + "/missing")
    print("MISS " + (string)r3.status + " " + r3.reason + " " + r3.body)
    print("MISS ok " + (string)r3.ok())

    thread.Thread.join(th)
    g_srv.close()
    print("server closed " + (string)!g_srv.isOpen())

    var u = new HttpUrl("http://127.0.0.1:8080/a/b?x=1")
    print("url " + u.host + ":" + (string)u.port + " " + u.target())
    print("query " + net.http_query_get(u.query, "x"))
    print("encode " + net.http_url_encode("a b&c") + " decode " + net.http_url_decode("a%20b%26c"))
    print("done")
}
