// 27 优化器语义：常量传播、强度削弱、死代码消除都不改变结果
function main(): void {
    // 常量传播：n 之后没有被赋值 → 后续读取直接用 7
    var n = 7
    print("n*3 " + (string)(n * 3))

    // 被重新赋值 → 不传播
    var m = 1
    m = 5
    print("m+1 " + (string)(m + 1))

    // 分支里赋值 → 不传播
    var k = 0
    if n > 3 {
        k = 9
    }
    print("k " + (string)k)

    // 强度削弱：负数除法/取模仍按截断语义
    var a = 0 - 7
    print("neg " + (string)(a / 2) + " " + (string)(a % 2) + " " +
          (string)(7 / 2) + " " + (string)(7 % 2))
    var b = 0 - 8
    print("neg2 " + (string)(b / 4) + " " + (string)(b % 4))
    print("pos " + (string)(16 / 8) + " " + (string)(16 % 8) + " " +
          (string)(15 / 8) + " " + (string)(15 % 8))

    // 乘法强度削弱：x * 2^k → x << k
    var c = 5
    print("c*8 " + (string)(c * 8))
    var d = 0 - 3
    print("d*4 " + (string)(d * 4))

    // 死代码：未使用变量与纯表达式语句会被删掉（结果不变）
    var unused = 42
    n + 1
    print("done " + (string)n)
}
