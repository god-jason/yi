// 26 inline：调用点展开（"inline + 函数体只有一条 return 表达式"才会展开）
inline function add1(x: int): int {
    return x + 1
}

inline function square(x: int): int {
    return x * x
}

inline function lerp(a: int, b: int, t: int): int {
    return a + (b - a) * t / 100
}

// 多语句函数即使标了 inline 也不会展开（没有语句级内联）
inline function clampPositive(x: int): int {
    var t = x
    if t < 0 {
        t = 0
    }
    return t
}

function main(): void {
    // 展开后与常量折叠叠加：square(7) 直接变成 49
    print("add1 " + (string)add1(41))
    print("square " + (string)square(7))

    var x = 9
    print("x " + (string)x + " 平方 " + (string)square(x) + " 加一 " + (string)add1(square(x)))

    print("lerp " + (string)lerp(0, 200, 25))
    print("lerp " + (string)lerp(100, 0, 30))

    print("clamp " + (string)clampPositive(0 - 5) + " / " + (string)clampPositive(8))
}
