// 快速排序（递归 + 下标读写，与 sort.c / sort.go 算法一致）
import "os"
import "strconv"

function qsort2(a: Vector<int>, lo: int, hi: int) {
    if lo >= hi {
        return
    }
    var p = a[(lo + hi) / 2]
    var i = lo
    var j = hi
    while i <= j {
        while a[i] < p {
            i += 1
        }
        while a[j] > p {
            j -= 1
        }
        if i <= j {
            var t = a[i]
            a[i] = a[j]
            a[j] = t
            i += 1
            j -= 1
        }
    }
    qsort2(a, lo, j)
    qsort2(a, i, hi)
}

function main(): int {
    var n = 200000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var a: Vector<int> = []
    var seed = 12345
    var i = 0
    while i < n {
        seed = (seed * 1103515245 + 12345) & 1073741823
        a.add(seed % 1000000)
        i += 1
    }
    qsort2(a, 0, n - 1)
    var sum = 0
    i = 0
    while i < n {
        sum = sum + a[i]
        i += 1000
    }
    print("RESULT", sum + a[0] + a[n - 1])
    return 0
}
