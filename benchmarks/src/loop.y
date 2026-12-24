// 整数算术循环：与 loop.c / loop.go 算法一致
import "os"
import "strconv"

function main(): int {
    var n = 20000000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var i = 0
    var acc = 0
    while i < n {
        acc = (acc + i * 7 + 3) % 1000000007
        i += 1
    }
    print("RESULT", acc)
    return 0
}
