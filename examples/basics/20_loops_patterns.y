// 20 循环模式：九九表、金字塔、菱形、斐波那契三角


import "core"

function main(): void {
    print("九九乘法表（下三角）")
    for i in 1..=9 {
        var line = ""
        for j in 1..=i {
            line = line + (string)j + "x" + (string)i + "=" + (string)(i * j) + "\t"
        }
        print(line)
    }

    print("星号金字塔")
    var n = 5
    for row in 1..=n {
        var pad = ""
        var k = 0
        while k < n - row {
            pad = pad + " "
            k += 1
        }
        var stars = core.str_repeat("*", row * 2 - 1)
        print(pad + stars)
    }

    print("菱形")
    for row in 1..=n {
        print(core.str_repeat(" ", n - row) + core.str_repeat("#", row * 2 - 1))
    }
    for row in 1..n {
        var r = n - row
        print(core.str_repeat(" ", n - r) + core.str_repeat("#", r * 2 - 1))
    }

    print("斐波那契前 12 项")
    var a = 0
    var b = 1
    var i = 0
    var text = ""
    while i < 12 {
        if i > 0 {
            text = text + ","
        }
        text = text + (string)a
        var t = a + b
        a = b
        b = t
        i += 1
    }
    print(text)

    print("计数型循环累加 1..100")
    var total = 0
    for v in 1..=100 {
        total += v
    }
    print("sum=" + (string)total)
}
