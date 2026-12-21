// 08 字符串：内建方法与逐字符处理


import "strconv"

function main(): void {
    var s = "  Hello, YI World  "
    print("原始 [" + s + "]")
    print("长度 " + (string)s.length)
    print("去掉两端 [" + s.trim() + "]")
    print("大写 " + s.toUpperCase())
    print("小写 " + s.toLowerCase())
    print("包含 YI " + (string)s.contains("YI"))
    print("找 World " + (string)s.indexOf("World"))
    print("子串 " + s.substring(9, 2))
    var parts = s.trim().split(", ")
    print("切分 " + (string)parts.length + " 段")
    for p in parts {
        print("  段 [" + p + "]")
    }
    print("替换 " + s.trim().replace("World", "语言"))
    print("前缀 " + (string)"YI".startsWith("Y"))
    print("后缀 " + (string)"YI".endsWith("I"))
    print("空串 " + (string)"".isEmpty())

    // 逐字符
    var word = "abc"
    var out = ""
    var i = word.length - 1
    while i >= 0 {
        out = out + word.substring(i, 1)
        i -= 1
    }
    print("反转 " + out)

    // 字符编码
    print("首字符码 " + (string)"A".charCodeAt(0))
    print("逐码输出 " + (string)"YI".charCodeAt(0) + "," + (string)"YI".charCodeAt(1))

    // 字符串 -> 数字
    print("解析整数 " + (string)strconv.atoi("2048"))
    print("解析浮点 " + (string)strconv.parse_float("3.5"))
    print("数字转字符串 " + (string)42 + " " + (string)1.25)
}
