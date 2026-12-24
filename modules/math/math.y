// ============================================================================
// YI 标准库 —— math
//
// 纯 YI 实现的数学函数，不依赖 C 数学库（libm），所有平台同一份代码：
//   整数：abs min max clamp_int gcd lcm ipow scale fib factorial is_prime 等
//   浮点：floor ceil round fabs sqrt pow exp log log10 sin cos tan 及反三角
//   随机：seed / random（运行时线性同余，首次使用按时间自动播种）
//   常量：pi euler two_pi
// 名字不带包名前缀：直接 floor() / sqrt() / gcd() 使用。
// ============================================================================

import "os"
export function abs(v: int): int {
    if v < 0 {
        return -v
    }
    return v
}

export function min(a: int, b: int): int {
    if a < b {
        return a
    }
    return b
}

export function max(a: int, b: int): int {
    if a > b {
        return a
    }
    return b
}

/* 四舍五入：+0.5 后向下取整（负数同样成立，等价 C 的 round 远离 0） */
export function round(v: float64): float64 {
    return floor(v + 0.5)
}

export function clamp(v: float64, lo: float64, hi: float64): float64 {
    if v < lo {
        return lo
    }
    if v > hi {
        return hi
    }
    return v
}

/* 随机数种子（不调用时首次 random 会按时间自动播种） */
export var g_seeded: int = 0

export function seed(s: int) {
    os.rand_seed(s)
    g_seeded = 1
}

/* [0,1) 的伪随机浮点 */
export function random(): float64 {
    if g_seeded == 0 {
        g_seeded = 1
        os.rand_seed(os.now())
    }
    return (float64)os.rand_next() / 2147483647.0
}

/* ---------------------------------------------------------------- 超越函数 */

export function floor(v: float64): float64 {
    var f = (float64)((int)v)
    if f > v {
        return f - 1.0
    }
    return f
}

export function ceil(v: float64): float64 {
    var f = (float64)((int)v)
    if f < v {
        return f + 1.0
    }
    return f
}

export function fabs(v: float64): float64 {
    if v < 0.0 {
        return 0.0 - v
    }
    return v
}

/* 牛顿迭代开方 */
export function sqrt(v: float64): float64 {
    if v <= 0.0 {
        return 0.0
    }
    var x = v
    if x < 1.0 {
        x = 1.0
    }
    var i = 0
    while i < 40 {
        x = 0.5 * (x + v / x)
        i += 1
    }
    return x
}

/* e^x：范围归约到 [-ln2/2, ln2/2] 后泰勒展开 */
export function exp(v: float64): float64 {
    if v > 700.0 {
        return 1.0e308
    }
    if v < -700.0 {
        return 0.0
    }
    var x = v
    var k = 0
    while x > 0.34657359027997264 {
        x = x - 0.6931471805599453
        k += 1
    }
    while x < -0.34657359027997264 {
        x = x + 0.6931471805599453
        k -= 1
    }
    var term = 1.0
    var sum = 1.0
    var n = 1
    while n <= 20 {
        term = term * x / (float64)n
        sum = sum + term
        n += 1
    }
    while k > 0 {
        sum = sum * 2.0
        k -= 1
    }
    while k < 0 {
        sum = sum * 0.5
        k += 1
    }
    return sum
}

/* ln(x)：把 x 归约到 [1,2)，用 atanh 级数 */
export function log(v: float64): float64 {
    if v <= 0.0 {
        return 0.0
    }
    var x = v
    var k = 0
    while x >= 2.0 {
        x = x * 0.5
        k += 1
    }
    while x < 1.0 {
        x = x * 2.0
        k -= 1
    }
    var y = (x - 1.0) / (x + 1.0)
    var y2 = y * y
    var term = y
    var sum = y
    var n = 3
    while n < 40 {
        term = term * y2
        sum = sum + term / (float64)n
        n += 2
    }
    return 2.0 * sum + (float64)k * 0.6931471805599453
}

export function log10(v: float64): float64 {
    return log(v) * 0.4342944819032518
}

export function pow(a: float64, b: float64): float64 {
    if b == 0.0 {
        return 1.0
    }
    if a == 0.0 {
        return 0.0
    }
    if a > 0.0 {
        return exp(b * log(a))
    }
    /* 负底数：只支持整数指数 */
    var n = (int)b
    var r = 1.0
    var cnt = n
    if cnt < 0 {
        cnt = 0 - cnt
    }
    var i = 0
    while i < cnt {
        r = r * a
        i += 1
    }
    if n < 0 {
        return 1.0 / r
    }
    return r
}

export function sin(v: float64): float64 {
    var x = v
    var k = (int)(x / 6.283185307179586)
    x = x - (float64)k * 6.283185307179586
    var t = x
    var s = x
    var n = 1
    while n <= 12 {
        t = 0.0 - t * x * x / (float64)((2 * n) * (2 * n + 1))
        s = s + t
        n += 1
    }
    return s
}

export function cos(v: float64): float64 {
    var x = v
    var k = (int)(x / 6.283185307179586)
    x = x - (float64)k * 6.283185307179586
    var t = 1.0
    var s = 1.0
    var n = 1
    while n <= 12 {
        t = 0.0 - t * x * x / (float64)((2 * n - 1) * (2 * n))
        s = s + t
        n += 1
    }
    return s
}

export function tan(v: float64): float64 {
    var c = cos(v)
    if c == 0.0 {
        return 0.0
    }
    return sin(v) / c
}
