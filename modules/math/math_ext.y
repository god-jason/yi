// ============================================================================
// YI 标准库 —— math/math_ext
// 数学工具（平台无关），名字以 math_ 前缀，包装内建 Math。
// ============================================================================

export function math_isEven(n: int): bool {
    return n % 2 == 0
}

export function math_isOdd(n: int): bool {
    return n % 2 != 0
}

export function math_absInt(n: int): int {
    if n < 0 {
        return -n
    }
    return n
}

export function math_gcd(a: int, b: int): int {
    var x = math_absInt(a)
    var y = math_absInt(b)
    while y != 0 {
        var t = x % y
        x = y
        y = t
    }
    return x
}

export function math_lcm(a: int, b: int): int {
    var g = math_gcd(a, b)
    if g == 0 {
        return 0
    }
    return math_absInt(a / g * b)
}

export function math_ipow(base: int, exp: int): int {
    var result = 1
    var i = 0
    while i < exp {
        result = result * base
        i += 1
    }
    return result
}

export function math_clampInt(v: int, lo: int, hi: int): int {
    if v < lo {
        return lo
    }
    if v > hi {
        return hi
    }
    return v
}

export function math_scale(v: int, fromLo: int, fromHi: int, toLo: int, toHi: int): int {
    if fromHi == fromLo {
        return toLo
    }
    return toLo + (v - fromLo) * (toHi - toLo) / (fromHi - fromLo)
}

/* 保留 digits 位小数（四舍五入） */
export function math_roundTo(v: float, digits: int): float {
    var f = Math.pow(10.0, (float)digits)
    return Math.round(v * f) / f
}

export function math_isPrime(n: int): bool {
    if n < 2 {
        return false
    }
    if n < 4 {
        return true
    }
    var i = 2
    while i * i <= n {
        if n % i == 0 {
            return false
        }
        i += 1
    }
    return true
}

export function math_factorial(n: int): int {
    var r = 1
    var i = 2
    while i <= n {
        r = r * i
        i += 1
    }
    return r
}

/* 斐波那契（迭代） */
export function math_fib(n: int): int {
    if n <= 1 {
        return n
    }
    var a = 0
    var b = 1
    var i = 2
    while i <= n {
        var t = a + b
        a = b
        b = t
        i += 1
    }
    return b
}

/* 整数平方根（向下取整） */
export function math_sqrtInt(n: int): int {
    if n <= 0 {
        return 0
    }
    var x = n
    var y = (x + 1) / 2
    while y < x {
        x = y
        y = (x + n / x) / 2
    }
    return x
}

export function math_isPerfectSquare(n: int): bool {
    if n < 0 {
        return false
    }
    var r = math_sqrtInt(n)
    return r * r == n
}

/* 直角三角形斜边 */
export function math_hypot(a: float, b: float): float {
    return Math.sqrt(a * a + b * b)
}

/* 整数各位之和 */
export function math_digitSum(n: int): int {
    var v = math_absInt(n)
    var s = 0
    while v > 0 {
        s += v % 10
        v = v / 10
    }
    return s
}

/* 整数位数 */
export function math_digitCount(n: int): int {
    var v = math_absInt(n)
    var c = 1
    while v >= 10 {
        v = v / 10
        c += 1
    }
    return c
}

/* 数字反转（123 -> 321） */
export function math_reverseInt(n: int): int {
    var neg = n < 0
    var v = math_absInt(n)
    var r = 0
    while v > 0 {
        r = r * 10 + v % 10
        v = v / 10
    }
    if neg {
        return -r
    }
    return r
}

/* 浮点近似相等（相对误差） */
export function math_near(a: float, b: float, eps: float): bool {
    var d = a - b
    if d < 0.0 {
        d = -d
    }
    return d <= eps
}

