// 23 浮点运算：精度、比较、取整、格式化与迭代收敛
function main(): void {
    var a = 0.1
    var b = 0.2
    var sum = a + b
    print("0.1+0.2 = " + (string)sum)
    print("近似等于 0.3 " + (string)near(sum, 0.3, 0.0000001))

    print("除法 " + (string)(7.0 / 2.0))
    print("乘法 " + (string)(1.5 * 1.5))
    print("减法 " + (string)(1.0 - 0.75))

    print("floor " + (string)floor(2.7) + " ceil " + (string)ceil(2.1) +
          " round " + (string)round(2.5))
    print("sqrt(2) " + (string)sqrt(2.0))
    print("pow(2,0.5) " + (string)pow(2.0, 0.5))
    print("log(e) " + (string)log(2.718281828) + " log10(1000) " + (string)log10(1000.0))

    print("roundTo " + (string)round_to(3.14159265, 3))

    // 牛顿迭代求平方根
    var target = 2.0
    var guess = 1.0
    var it = 0
    while it < 20 {
        guess = (guess + target / guess) / 2.0
        it += 1
    }
    print("牛顿迭代 sqrt(2) " + (string)guess)

    // 级数近似 e
    var e = 1.0
    var term = 1.0
    var n = 1
    while n <= 10 {
        term = term / (float)n
        e += term
        n += 1
    }
    print("级数近似 e " + (string)e)

    // 整数与浮点混合
    var total = 0.0
    var xs: Vector<int> = [1, 2, 3, 4]
    for v in xs {
        total += (float)v
    }
    print("平均 " + (string)(total / (float)xs.length))
}
