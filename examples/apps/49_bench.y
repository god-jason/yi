// 49 微型基准：循环、数组、映射、字符串与递归的耗时对比


import "time"

function fib(n: int): int {
    if n < 2 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}

function main(): void {
    var t0 = time.now_ms()

    var total = 0
    var i = 0
    while i < 2000000 {
        total += i
        i += 1
    }
    var t1 = time.now_ms()
    print("循环 2000000 次 合计 " + (string)total + " 耗时 " + (string)(t1 - t0) + "ms")

    var xs: Vector<int> = []
    i = 0
    while i < 20000 {
        xs.add(i)
        i += 1
    }
    var sum2 = 0
    for v in xs {
        sum2 += v
    }
    var t2 = time.now_ms()
    print("数组 20000 元素 合计 " + (string)sum2 + " 耗时 " + (string)(t2 - t1) + "ms")

    var m = new Map<string, int>()
    i = 0
    while i < 5000 {
        m.set((string)i, i * 2)
        i += 1
    }
    var sum3 = 0
    for k in m.keys() {
        sum3 += m[k]
    }
    var t3 = time.now_ms()
    print("映射 5000 键 合计 " + (string)sum3 + " 耗时 " + (string)(t3 - t2) + "ms")

    var s = ""
    i = 0
    while i < 2000 {
        s = s + "x"
        i += 1
    }
    var t4 = time.now_ms()
    print("字符串拼接 2000 次 长度 " + (string)s.length + " 耗时 " + (string)(t4 - t3) + "ms")

    var f = fib(24)
    var t5 = time.now_ms()
    print("递归 fib(24) = " + (string)f + " 耗时 " + (string)(t5 - t4) + "ms")

    print("总耗时 " + (string)(t5 - t0) + "ms")
    print("基准完成 " + (string)(t5 >= t0))
}
