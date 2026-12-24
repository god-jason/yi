// 动态数组：追加、步长遍历、按索引随机读写（与 array.c / array.go 算法一致）
import "os"
import "strconv"

function main(): int {
    var n = 2000000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var a: int[] = new int[](n)
    var i = 0
    while i < n {
        a[i] = i * 2
        i += 1
    }
    var sum = 0
    i = 0
    while i < n {
        if i % 13 == 0 {
            sum = sum + a[i]
        }
        i += 1
    }
    var j = 0
    while j < n {
        var k = (j * 2654435761) % n
        a[k] = a[k] + 1
        j += 1
    }
    print("RESULT", sum + a[0] + a[n - 1])
    return 0
}
