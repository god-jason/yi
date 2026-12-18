// ============================================================================
// YI 标准库 —— math/math_ext
// 数学工具（平台无关），名字以 math_ 前缀，包装内建 Math。
// ============================================================================

function math_isEven(n: int): bool {
    return n % 2 == 0
}

function math_isOdd(n: int): bool {
    return n % 2 != 0
}

function math_absInt(n: int): int {
    if n < 0 {
        return -n
    }
    return n
}

function math_gcd(a: int, b: int): int {
    var x = math_absInt(a)
    var y = math_absInt(b)
    while y != 0 {
        var t = x % y
        x = y
        y = t
    }
    return x
}

function math_lcm(a: int, b: int): int {
    var g = math_gcd(a, b)
    if g == 0 {
        return 0
    }
    return math_absInt(a / g * b)
}

function math_ipow(base: int, exp: int): int {
    var result = 1
    var i = 0
    while i < exp {
        result = result * base
        i += 1
    }
    return result
}

function math_clampInt(v: int, lo: int, hi: int): int {
    if v < lo {
        return lo
    }
    if v > hi {
        return hi
    }
    return v
}

function math_scale(v: int, fromLo: int, fromHi: int, toLo: int, toHi: int): int {
    if fromHi == fromLo {
        return toLo
    }
    return toLo + (v - fromLo) * (toHi - toLo) / (fromHi - fromLo)
}

/* 保留 digits 位小数（四舍五入） */
function math_roundTo(v: float, digits: int): float {
    var f = Math.pow(10.0, (float)digits)
    return Math.round(v * f) / f
}

function math_isPrime(n: int): bool {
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
