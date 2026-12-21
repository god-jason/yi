// 33 标准库 encoding：Encoder/Decoder 编解码器（raw/base64/json/yaml）+ JSON/YAML 工具


import "encoding"
import "crypto"
import "core"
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
        if s.length >= 2 && s.charCodeAt(0) == '*' {
            s = s.substring(1, s.length - 2)
        }
        return s
    }
}

/* 接口参数：任何结构匹配的类都能传进来 */
function encodeWith(enc: encoding.Encoder, text: string): string {
    return enc.name() + ":" + enc.encode(text)
}

function decodeWith(dec: encoding.Decoder, text: string): string {
    return dec.name() + ":" + dec.decode(text)
}

function main(): void {
    /* --- 1) 注册表与内置编码器 */
    print("encoding.formats " + core.str_join(encoding.formats(), ","))
    var text = "YI 编码"
    var b64 = encoding.encoder_for("base64").encode(text)
    print("base64 " + b64)
    print("base64 roundtrip " + (string)(encoding.decoder_for("base64").decode(b64) == text))
    print("json scalar " + encoding.encoder_for("json").encode("a\"b"))
    print("yaml scalar " + encoding.encoder_for("yaml").encode("a:b"))
    print("encoding.transcode base64->raw " + encoding.transcode("base64", "raw", b64))

    /* --- 2) 自定义编码器（结构匹配 Encoder/Decoder 接口） */
    var star = new StarCodec()
    print(encodeWith(star, "hi"))
    print(decodeWith(star, "*hi*"))

    /* --- 3) JSON 结构化构造与读取 */
    var cfg = encoding.json_object(["host", encoding.json_quote("127.0.0.1"), "port", encoding.json_number(8080),
                           "debug", encoding.json_bool(true)])
    print("json " + cfg)
    print("json port " + (string)encoding.json_get_int(cfg, "port", 0))
    print("json host is string " + (string)encoding.json_is_string(cfg, "host"))
    print("json keys " + core.str_join(encoding.json_keys(cfg), ","))

    /* --- 4) YAML：键值、引号、块标量 */
    var yml = encoding.yaml_object(["name", "demo", "port", "8080", "debug", "true"])
    print("yaml has port " + (string)encoding.yaml_has(yml, "port"))
    print("yaml port " + (string)encoding.yaml_get_int(yml, "port", 0))
    print("yaml debug " + (string)encoding.yaml_get_bool(yml, "debug", false))
    print("yaml keys " + core.str_join(encoding.yaml_keys(yml), ","))
    var block = "note: |\n  第一行\n  第二行\n"
    print("yaml block " + encoding.yaml_get(block, "note").replace("\n", "/"))

    /* --- 5) JSON ↔ YAML */
    var y2 = encoding.yaml_from_json(cfg)
    print("yaml from json " + y2.replace("\n", ";"))
    print("json from yaml " + encoding.json_from_yaml(y2))

    /* --- 6) 十六进制 */
    print("hex " + crypto.hex_encode("YI"))
    print("hex back " + (string)(crypto.hex_decode(crypto.hex_encode("YI")) == "YI"))
}
