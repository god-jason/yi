// 03 运算符：算术、比较、逻辑、位运算、复合赋值、三元与自增
function main(): void {
    var a = 17
    var b = 5
    print("加 " + (string)(a + b))
    print("减 " + (string)(a - b))
    print("乘 " + (string)(a * b))
    print("除 " + (string)(a / b))
    print("模 " + (string)(a % b))

    print("相等 " + (string)(a == b) + " 不等 " + (string)(a != b))
    print("小于 " + (string)(a < b) + " 大于等于 " + (string)(a >= b))

    print("与非 " + (string)(true && !false) + " 或 " + (string)(false || true))

    print("位与 " + (string)(a & b) + " 位或 " + (string)(a | b) + " 异或 " + (string)(a ^ b))
    print("左移 " + (string)(a << 1) + " 右移 " + (string)(a >> 1) + " 取反 " + (string)(~b))

    var acc = 10
    acc += 5
    acc -= 3
    acc *= 2
    acc /= 4
    acc %= 5
    print("复合赋值 " + (string)acc)

    acc += 1
    print("自增 " + (string)acc)
    acc -= 1
    print("自减 " + (string)acc)

    var bigger = a > b ? a : b
    print("三元 " + (string)bigger)

    var f = 1.5 * 2.0 + 0.25
    print("浮点 " + (string)f)
    print("浮点比较 " + (string)(f > 3.0))
}
