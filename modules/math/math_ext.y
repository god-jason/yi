// ============================================================================
// YI 标准库 —— math/math_ext
// 数学工具（平台无关），名字以 math_ 前缀，包装内建 Math。
// ============================================================================

export function is_even(n: int): bool {
    return n % 2 == 0
}

export function is_odd(n: int): bool {
    return n % 2 != 0
}

export function abs_int(n: int): int {
    if n < 0 {
        return -n
    }
    return n
}

export function gcd(a: int, b: int): int {
    var x = abs_int(a)
    var y = abs_int(b)
    while y != 0 {
        var t = x % y
        x = y
        y = t
    }
    return x
}

export function lcm(a: int, b: int): int {
    var g = gcd(a, b)
    if g == 0 {
        return 0
    }
    return abs_int(a / g * b)
}

export function ipow(base: int, exp: int): int {
    var result = 1
    var i = 0
    while i < exp {
        result = result * base
        i += 1
    }
    return result
}

export function clamp_int(v: int, lo: int, hi: int): int {
    if v < lo {
        return lo
    }
    if v > hi {
        return hi
    }
    return v
}

export function scale(v: int, fromLo: int, fromHi: int, toLo: int, toHi: int): int {
    if fromHi == fromLo {
        return toLo
    }
    return toLo + (v - fromLo) * (toHi - toLo) / (fromHi - fromLo)
}

/* 保留 digits 位小数（四舍五入） */
export function round_to(v: float64, digits: int): float64 {
    var f = pow10(digits)
    return round(v * f) / f
}

export function is_prime(n: int): bool {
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

export function factorial(n: int): int {
    var r = 1
    var i = 2
    while i <= n {
        r = r * i
        i += 1
    }
    return r
}

/* 斐波那契（迭代） */
export function fib(n: int): int {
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
export function sqrt_int(n: int): int {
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

export function is_perfect_square(n: int): bool {
    if n < 0 {
        return false
    }
    var r = sqrt_int(n)
    return r * r == n
}

/* 直角三角形斜边 */
export function hypot(a: float64, b: float64): float64 {
    return sqrt(a * a + b * b)
}

/* 整数各位之和 */
export function digit_sum(n: int): int {
    var v = abs_int(n)
    var s = 0
    while v > 0 {
        s += v % 10
        v = v / 10
    }
    return s
}

/* 整数位数 */
export function digit_count(n: int): int {
    var v = abs_int(n)
    var c = 1
    while v >= 10 {
        v = v / 10
        c += 1
    }
    return c
}

/* 数字反转（123 -> 321） */
export function reverse_int(n: int): int {
    var neg = n < 0
    var v = abs_int(n)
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
export function near(a: float64, b: float64, eps: float64): bool {
    var d = a - b
    if d < 0.0 {
        d = -d
    }
    return d <= eps
}

/* ---------------------------------------------------------------- 浮点扩展
 * 与 C 库一致的接口（floor/ceil/sqrt/pow/exp/log/log10/sin/cos/tan…）在
 * math.y 及各平台文件里；这里补充反三角函数、开立方、log2、常量与插值，
 * 结果精度足够绘图/统计。
 */

export function pi(): float64 {
    return 3.141592653589793
}

export function euler(): float64 {
    return 2.718281828459045
}

export function two_pi(): float64 {
    return 6.283185307179586
}

/* 10 的 n 次方（浮点，n 可为负） */
export function pow10(n: int): float64 {
    var v = 1.0
    var i = 0
    if n >= 0 {
        while i < n {
            v = v * 10.0
            i += 1
        }
    } else {
        while i < -n {
            v = v / 10.0
            i += 1
        }
    }
    return v
}

/* 反正切：|x|>1 取倒数，两次半角归约后泰勒展开 */
export function atan(x: float64): float64 {
    var v = x
    var neg = false
    if v < 0.0 {
        neg = true
        v = -v
    }
    var invert = false
    if v > 1.0 {
        v = 1.0 / v
        invert = true
    }
    v = v / (1.0 + sqrt(1.0 + v * v))
    v = v / (1.0 + sqrt(1.0 + v * v))
    var term = v
    var sum = v
    var v2 = v * v
    var n = 1
    while n < 18 {
        term = -term * v2
        sum = sum + term / (float64)(2 * n + 1)
        n += 1
    }
    var res = sum * 4.0
    if invert {
        res = pi() / 2.0 - res
    }
    if neg {
        res = -res
    }
    return res
}

/* 四象限反正切 */
export function atan2(y: float64, x: float64): float64 {
    var pi = pi()
    if x > 0.0 {
        return atan(y / x)
    }
    if x < 0.0 {
        if y >= 0.0 {
            return atan(y / x) + pi
        }
        return atan(y / x) - pi
    }
    if y > 0.0 {
        return pi / 2.0
    }
    if y < 0.0 {
        return -pi / 2.0
    }
    return 0.0
}

export function asin(x: float64): float64 {
    var v = x
    if v > 1.0 {
        v = 1.0
    }
    if v < -1.0 {
        v = -1.0
    }
    if v == 1.0 {
        return pi() / 2.0
    }
    if v == -1.0 {
        return -pi() / 2.0
    }
    return atan(v / sqrt(1.0 - v * v))
}

export function acos(x: float64): float64 {
    return pi() / 2.0 - asin(x)
}

/* 立方根（牛顿迭代两次） */
export function cbrt(x: float64): float64 {
    if x == 0.0 {
        return 0.0
    }
    if x < 0.0 {
        return -cbrt(-x)
    }
    var y = exp(log(x) / 3.0)
    var k = 0
    while k < 2 {
        y = y - (y * y * y - x) / (3.0 * y * y)
        k += 1
    }
    return y
}

export function log2(x: float64): float64 {
    if x <= 0.0 {
        return 0.0
    }
    return log(x) / 0.6931471805599453
}

/* 弧度 / 角度互换 */
export function deg_to_rad(deg: float64): float64 {
    return deg * pi() / 180.0
}

export function rad_to_deg(rad: float64): float64 {
    return rad * 180.0 / pi()
}

/* 线性插值 */
export function lerp(a: float64, b: float64, t: float64): float64 {
    return a + (b - a) * t
}

/* 浮点区间夹取 */

/* 符号：负数 -1，零 0，正数 1 */
export function sign(x: float64): int {
    if x < 0.0 {
        return -1
    }
    if x > 0.0 {
        return 1
    }
    return 0
}

/* 浮点幂：整数指数走快速连乘，其余走 exp(b*ln a)；负底数仅支持整数指数 */
export function pow_f(a: float64, b: float64): float64 {
    if b == 0.0 {
        return 1.0
    }
    var base = a
    var neg = false
    if base < 0.0 {
        var ib = (int)b
        if (float64)ib != b {
            return 0.0
        }
        if ib % 2 != 0 {
            neg = true
        }
        base = -base
    }
    if base == 0.0 {
        return 0.0
    }
    var ni = (int)b
    if (float64)ni == b && ni >= 0 && ni <= 32 {
        var p = 1.0
        var i = 0
        while i < ni {
            p = p * base
            i += 1
        }
        if neg {
            return -p
        }
        return p
    }
    var v = exp_log(base, b)
    if neg {
        return -v
    }
    return v
}

/* exp(b * ln a)：单独成函数，避免复杂分支里直接调用内建浮点函数 */
function exp_log(a: float64, b: float64): float64 {
    return exp(b * log(a))
}

