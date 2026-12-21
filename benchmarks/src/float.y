// 浮点计算：sqrt + 乘加 + 截断，与 float.c / float.go 算法一致
function main(): void {
    var n = 4000000
    if rt_os_argc() > 1 {
        n = rt_os_argv(1).toInt()
    }
    var sum: float = 0.0
    var acc = 0
    var i = 0
    while i < n {
        var x = (float)i * 0.5 + 0.25
        var r = sqrt(x) * 1.5 + x * 0.125
        sum = sum + r
        acc = (acc + (int)(r * 1000.0)) % 1000000007
        i += 1
    }
    acc = (acc + (int)(sum / 1000.0)) % 1000000007
    print("RESULT", acc)
}
