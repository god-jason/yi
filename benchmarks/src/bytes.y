// 字节缓冲：逐字节写入 + 32 位小端读取，与 bytes.c / bytes.go 算法一致
import "os"
import "strconv"

function main(): int {
    var n = 6000000
    if os.args().length > 0 {
        n = strconv.parse_int(os.argv(1), 10)
    }
    var b = new Buffer()
    b.resize(n)
    var i = 0
    while i < n {
        b.setUint8(i, (i * 7 + 3) & 255)
        i += 1
    }
    var sum = 0
    i = 0
    while i + 4 <= n {
        sum = sum + b.getUint32(i)
        i += 4
    }
    print("RESULT", sum + b.getUint8(0) + b.getUint8(n - 1))
    return 0
}
