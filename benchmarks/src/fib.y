// 递归 fib(n)：与 fib.c / fib.go 算法一致
function fib(n: int): int {
    if n < 2 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}

function main(): void {
    var n = 30
    if rt_os_argc() > 1 {
        n = atoi(rt_os_argv(1))
    }
    print("RESULT", fib(n))
}
