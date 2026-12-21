// 26 标准库 json：构造与读取扁平 JSON
class Config {
    var host: string = ""
    var port: int = 0
    var debug: bool = false

    init(host: string, port: int, debug: bool) {
        this.host = host
        this.port = port
        this.debug = debug
    }

    toText(): string {
        var pairs: Vector<string> = []
        pairs.add("host")
        pairs.add(json_quote(this.host))
        pairs.add("port")
        pairs.add(json_number(this.port))
        pairs.add("debug")
        pairs.add(json_bool(this.debug))
        return json_object(pairs)
    }

    static parse(text: string): Config {
        var c = new Config("", 0, false)
        c.host = json_get(text, "host")
        c.port = json_get_int(text, "port", 80)
        c.debug = json_get_bool(text, "debug", false)
        return c
    }

    show(): string {
        var flag = "关闭"
        if this.debug {
            flag = "开启"
        }
        return this.host + ":" + (string)this.port + " 调试" + flag
    }
}

function main(): void {
    var c = new Config("api.example.com", 8080, true)
    var text = c.toText()
    print("json " + text)
    print("length > 0 " + (string)(text.length > 0))

    var back = Config.parse(text)
    print("parsed " + back.show())
    print("has port " + (string)json_has(text, "port"))
    print("missing key " + (string)json_has(text, "timeout"))
    print("default fallback " + (string)json_get_int(text, "timeout", 30))

    print("keys " + str_join(json_keys(text), ","))

    var arr = json_array([json_number(1), json_number(2), json_quote("三")])
    print("array " + arr)

    var nested = json_object(["name", json_quote("YI"), "tags", arr])
    print("nested " + nested)

    print("escape " + json_quote("a\"b\nc"))
    print("float " + json_number_f(1.5))
}
