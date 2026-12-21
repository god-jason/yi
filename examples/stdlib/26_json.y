// 26 标准库 json：构造与读取扁平 JSON


import "encoding"
import "core"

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
        pairs.add(encoding.json_quote(this.host))
        pairs.add("port")
        pairs.add(encoding.json_number(this.port))
        pairs.add("debug")
        pairs.add(encoding.json_bool(this.debug))
        return encoding.json_object(pairs)
    }

    static parse(text: string): Config {
        var c = new Config("", 0, false)
        c.host = encoding.json_get(text, "host")
        c.port = encoding.json_get_int(text, "port", 80)
        c.debug = encoding.json_get_bool(text, "debug", false)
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
    print("has port " + (string)encoding.json_has(text, "port"))
    print("missing key " + (string)encoding.json_has(text, "timeout"))
    print("default fallback " + (string)encoding.json_get_int(text, "timeout", 30))

    print("keys " + core.str_join(encoding.json_keys(text), ","))

    var arr = encoding.json_array([encoding.json_number(1), encoding.json_number(2), encoding.json_quote("三")])
    print("array " + arr)

    var nested = encoding.json_object(["name", encoding.json_quote("YI"), "tags", arr])
    print("nested " + nested)

    print("escape " + encoding.json_quote("a\"b\nc"))
    print("float " + encoding.json_number_f(1.5))
}
