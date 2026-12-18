// 基础：算术、比较、逻辑、位运算、流程控制
function fib(n: int): int {
    if n < 2 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}

function main(): void {
    var a: int = 10
    var b: int = 3
    print("add", a + b)
    print("sub", a - b)
    print("mul", a * b)
    print("div", a / b)
    print("rem", a % b)
    print("float", 1.5 * 4.0)
    print("cmp", a > b, a == b, a != b)
    print("logic", a > 5 && b < 5, a < 5 || b < 5)
    print("bit", 6 & 3, 6 | 3, 6 ^ 3, 6 << 2, 6 >> 1)

    var i: int = 0
    var sum: int = 0
    while i < 5 {
        sum += i
        i++
    }
    print("while", sum)

    var total: int = 0
    for var k = 0; k < 5; k++ {
        if k == 2 {
            continue
        }
        if k == 4 {
            break
        }
        total += k
    }
    print("for", total)

    var r: int = 0
    for v in 1..=5 {
        r += v
    }
    print("range", r)

    print("fib", fib(10))

    var neg: int = -7
    print("neg", -neg, ~neg)

    var f: float = 3.75
    print("f", (int)f, f > 3.0)

    var t: int = 5
    var res = t > 3 ? 100 : 200
    print("ternary", res)
}
