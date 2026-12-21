// 字符串构造与字符访问（与 string.c / string.go 算法一致）
function main(): void {
    var n = 200000
    if rt_os_argc() > 1 {
        n = rt_os_argv(1).toInt()
    }
    var acc = 0
    var i = 0
    while i < n {
        var s = "item-" + (string)i
        acc = acc + s.length + s.charCodeAt(0)
        i += 1
    }
    print("RESULT", acc)
}
