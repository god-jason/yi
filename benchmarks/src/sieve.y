// 埃氏筛：字节标记表 + 素数计数与求和，与 sieve.c / sieve.go 算法一致
import "os"
import "strconv"

function main(): int {
    var n = 10000000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var f = new Buffer()
    f.resize(n + 1)
    var cnt = 0
    var sum = 0
    var i = 2
    while i <= n {
        if f.getUint8(i) == 0 {
            cnt = cnt + 1
            sum = sum + i
            var j = i + i
            while j <= n {
                f.setUint8(j, 1)
                j += i
            }
        }
        i += 1
    }
    print("RESULT", cnt * 1000000000000 + sum)
    return 0
}
