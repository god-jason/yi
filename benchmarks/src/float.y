// 浮点计算：sqrt + 乘加 + 截断，与 float.c / float.go 算法一致
import "math"
import "os"
import "strconv"

function main(): int {
    var n = 4000000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var sum: float64 = 0.0
    var acc = 0
    var i = 0
    while i < n {
        var x = (float64)i * 0.5 + 0.25
        var r = math.sqrt(x) * 1.5 + x * 0.125
        sum = sum + r
        acc = (acc + (int)(r * 1000.0)) % 1000000007
        i += 1
    }
    acc = (acc + (int)(sum / 1000.0)) % 1000000007
    print("RESULT", acc)
    return 0
}
