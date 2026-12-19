// 33 标准库 encoding：Encoder/Decoder 编解码器（raw/base64/json/yaml）+ JSON/YAML 工具

/* 自定义编解码器：只要实现 name/encode（或 decode），就能当 Encoder/Decoder 用 */
class StarCodec {
    var mark: string = "*"

    name(): string {
        return "star"
    }

    encode(text: string): string {
        return this.mark + text + this.mark
    }

    decode(text: string): string {
        var s = text
        if s.length >= 2 && s.charCodeAt(0) == 42 {
            s = s.substring(1, s.length - 2)
        }
        return s
    }
}

/* 接口参数：任何结构匹配的类都能传进来 */
function encodeWith(enc: Encoder, text: string): string {
    return enc.name() + ":" + enc.encode(text)
}

function decodeWith(dec: Decoder, text: string): string {
    return dec.name() + ":" + dec.decode(text)
}

function main(): void {
    /* --- 1) 注册表与内置编码器 */
    print("formats " + str_join(encoding_formats(), ","))
    var text = "YI 编码"
    var b64 = encoding_encoder("base64").encode(text)
    print("base64 " + b64)
    print("base64 roundtrip " + (string)(encoding_decoder("base64").decode(b64) == text))
    print("json scalar " + encoding_encoder("json").encode("a\"b"))
    print("yaml scalar " + encoding_encoder("yaml").encode("a:b"))
    print("transcode base64->raw " + encoding_transcode("base64", "raw", b64))

    /* --- 2) 自定义编码器（结构匹配 Encoder/Decoder 接口） */
    var star = new StarCodec()
    print(encodeWith(star, "hi"))
    print(decodeWith(star, "*hi*"))

    /* --- 3) JSON 结构化构造与读取 */
    var cfg = json_object(["host", json_quote("127.0.0.1"), "port", json_number(8080),
                           "debug", json_bool(true)])
    print("json " + cfg)
    print("json port " + (string)json_getInt(cfg, "port", 0))
    print("json host is string " + (string)json_isString(cfg, "host"))
    print("json keys " + str_join(json_keys(cfg), ","))

    /* --- 4) YAML：键值、引号、块标量 */
    var yml = yaml_object(["name", "demo", "port", "8080", "debug", "true"])
    print("yaml has port " + (string)yaml_has(yml, "port"))
    print("yaml port " + (string)yaml_getInt(yml, "port", 0))
    print("yaml debug " + (string)yaml_getBool(yml, "debug", false))
    print("yaml keys " + str_join(yaml_keys(yml), ","))
    var block = "note: |\n  第一行\n  第二行\n"
    print("yaml block " + yaml_get(block, "note").replace("\n", "/"))

    /* --- 5) JSON ↔ YAML */
    var y2 = yaml_fromJson(cfg)
    print("yaml from json " + y2.replace("\n", ";"))
    print("json from yaml " + json_fromYaml(y2))

    /* --- 6) 十六进制 */
    print("hex " + hex_encode("YI"))
    print("hex back " + (string)(hex_decode(hex_encode("YI")) == "YI"))
}
