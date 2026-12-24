// 递归 fib(n)：与 fib.c / fib.go 算法一致
import "os"
import "strconv"

function fib(n: int): int {
    if n < 2 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}

function main(): int {
    var n = 30
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    print("RESULT", fib(n))
    return 0
}
