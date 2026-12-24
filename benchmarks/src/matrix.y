// 矩阵乘法 N×N（扁平一维数组），与 matrix.c / matrix.go 算法一致
import "os"
import "strconv"

function main(): int {
    var n = 180
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var total = n * n
    var a: Vector<int> = []
    var b: Vector<int> = []
    var c: Vector<int> = []
    var i = 0
    while i < total {
        a.add((i * 7 + 3) % 97)
        b.add((i * 13 + 5) % 89)
        c.add(0)
        i += 1
    }
    i = 0
    while i < n {
        var j = 0
        while j < n {
            var s = 0
            var k = 0
            while k < n {
                s = s + a[i * n + k] * b[k * n + j]
                k += 1
            }
            c[i * n + j] = s
            j += 1
        }
        i += 1
    }
    var acc = 0
    i = 0
    while i < n {
        acc = acc + c[i * n + i] + c[i]
        i += 1
    }
    print("RESULT", acc)
    return 0
}
