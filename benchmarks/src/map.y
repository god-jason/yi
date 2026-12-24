// 哈希表：插入 + 查找（int 键，与 map.c / map.go 算法一致）
import "os"
import "strconv"

function main(): int {
    var n = 300000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var m = new Map<int, int>()
    var i = 0
    while i < n {
        m[i] = i * 3
        i += 1
    }
    var sum = 0
    i = 0
    while i < n {
        if m.has(i) {
            sum = sum + m[i]
        }
        i += 1
    }
    print("RESULT", sum + m.size())
    return 0
}
