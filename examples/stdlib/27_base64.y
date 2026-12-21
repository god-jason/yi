// 27 标准库 crypto/base64：Base64 与十六进制编解码


import "crypto"

function main(): void {
    var samples: Vector<string> = ["", "a", "ab", "abc", "Hello, YI!", "你好 YI"]
    for s in samples {
        var enc = crypto.base64_encode(s)
        var dec = crypto.base64_decode(enc)
        print("[" + s + "] -> " + enc + " -> [" + dec + "] 往返一致 " + (string)(dec == s))
    }

    print("标准向量 YI! " + crypto.base64_encode("YI!"))

    var h1 = crypto.hex_encode("YI")
    print("hex " + h1 + " back " + crypto.hex_decode(h1))
    print("hex 往返 " + (string)(crypto.hex_decode(crypto.hex_encode("标准库")) == "标准库"))

    // 解码带填充与不带填充都接受
    print("decode with pad " + crypto.base64_decode("SGVsbG8="))
    print("decode no pad " + crypto.base64_decode("SGVsbG8"))

    // 非法字符被忽略
    print("decode junk " + crypto.base64_decode("SGVs*bG8="))
}
