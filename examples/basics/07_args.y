// 07 默认参数与命名实参
function connect(host: string, port: int = 8080, tls: bool = false): string {
    var scheme = "http"
    if tls {
        scheme = "https"
    }
    return scheme + "://" + host + ":" + (string)port
}

function boxed(label: string, width: int = 20, fill: string = "-"): string {
    var body = label
    while body.length < width - 2 {
        body = body + fill
    }
    return "+" + body + "+"
}

function main(): void {
    print(connect("localhost"))
    print(connect("localhost", 9090))
    print(connect("example.com", 443, true))

    // 命名实参：顺序无关，可只给部分
    print(connect(host: "api.example.com", tls: true))
    print(connect(tls: false, host: "db.local", port: 5432))

    print(boxed("YI"))
    print(boxed(label: "命名", width: 12))
    print(boxed(fill: "=", width: 10, label: "混合"))
}
