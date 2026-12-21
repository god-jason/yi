// 整数算术循环：与 loop.c / loop.go 算法一致
function main(): void {
    var n = 20000000
    if rt_os_argc() > 1 {
        n = rt_os_argv(1).toInt()
    }
    var i = 0
    var acc = 0
    while i < n {
        acc = (acc + i * 7 + 3) % 1000000007
        i += 1
    }
    print("RESULT", acc)
}
