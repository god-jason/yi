// 字符串构造与字符访问（与 string.c / string.go 算法一致）
import "os"
import "strconv"

function main(): int {
    var n = 200000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var acc = 0
    var i = 0
    while i < n {
        var s = "item-" + (string)i
        acc = acc + s.length + s.charCodeAt(0)
        i += 1
    }
    print("RESULT", acc)
    return 0
}
