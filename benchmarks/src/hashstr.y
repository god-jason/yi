// 字符串键哈希表：构造键 + 插入 + 查找，与 hashstr.c / hashstr.go 算法一致
import "os"
import "strconv"

function main(): int {
    var n = 200000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var m = new Map<string, int>()
    var i = 0
    while i < n {
        m["k" + (string)i] = i * 3
        i += 1
    }
    var sum = 0
    i = 0
    while i < n {
        var k = "k" + (string)i
        if m.has(k) {
            sum = sum + m[k]
        }
        i += 1
    }
    print("RESULT", sum + m.size())
    return 0
}
