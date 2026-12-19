// 02 变量与类型：var/const、类型标注、类型推断、数值转换
function main(): void {
    var count = 10
    var name: string = "YI"
    var ratio: float = 0.75
    var ready: bool = true
    const limit: int = 100
    var nothing: int

    print("count=" + (string)count)
    print("name=" + name)
    print("ratio=" + (string)ratio)
    print("ready=" + (string)ready)
    print("limit=" + (string)limit)
    print("nothing=" + (string)nothing)

    // 整数与浮点互转
    var i: int = 7
    var f: float = (float)i / 2.0
    print("f=" + (string)f + " 截断=" + (string)(int)f)

    // 布尔与字符串互转
    print("bool=" + (string)true + " " + (string)false)
    print("拼接=" + (string)1 + "-" + (string)2.5 + "-" + "文本")
}
