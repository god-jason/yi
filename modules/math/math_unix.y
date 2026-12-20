// ============================================================================
// YI 标准库 —— math（Unix：Linux / darwin）
//
// 不依赖 libm 的纯 YI 实现：牛顿迭代开方、范围归约 + 泰勒级数求 exp/log/
// sin/cos，结果与 C 库接口语义一致（精度足够常规计算）。
// ============================================================================

export function math_floor(v: float): float {
    var f = (float)((int)v)
    if f > v {
        return f - 1.0
    }
    return f
}

export function math_ceil(v: float): float {
    var f = (float)((int)v)
    if f < v {
        return f + 1.0
    }
    return f
}

export function math_fabs(v: float): float {
    if v < 0.0 {
        return 0.0 - v
    }
    return v
}

/* 牛顿迭代开方 */
export function math_sqrt(v: float): float {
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
export function math_exp(v: float): float {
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
        term = term * x / (float)n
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
export function math_log(v: float): float {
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
        sum = sum + term / (float)n
        n += 2
    }
    return 2.0 * sum + (float)k * 0.6931471805599453
}

export function math_log10(v: float): float {
    return math_log(v) * 0.4342944819032518
}

export function math_pow(a: float, b: float): float {
    if b == 0.0 {
        return 1.0
    }
    if a == 0.0 {
        return 0.0
    }
    if a > 0.0 {
        return math_exp(b * math_log(a))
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

export function math_sin(v: float): float {
    var x = v
    var k = (int)(x / 6.283185307179586)
    x = x - (float)k * 6.283185307179586
    var t = x
    var s = x
    var n = 1
    while n <= 12 {
        t = 0.0 - t * x * x / (float)((2 * n) * (2 * n + 1))
        s = s + t
        n += 1
    }
    return s
}

export function math_cos(v: float): float {
    var x = v
    var k = (int)(x / 6.283185307179586)
    x = x - (float)k * 6.283185307179586
    var t = 1.0
    var s = 1.0
    var n = 1
    while n <= 12 {
        t = 0.0 - t * x * x / (float)((2 * n - 1) * (2 * n))
        s = s + t
        n += 1
    }
    return s
}

export function math_tan(v: float): float {
    var c = math_cos(v)
    if c == 0.0 {
        return 0.0
    }
    return math_sin(v) / c
}
