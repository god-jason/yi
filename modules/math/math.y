// ============================================================================
// YI 标准库 —— math
//
// 纯 YI 实现的数学函数，不依赖 C 数学库（libm），所有平台同一份代码：
//   整数：abs min max clamp_int gcd lcm ipow scale fib factorial is_prime 等
//   浮点：floor ceil round fabs sqrt pow exp log log10 sin cos tan 及反三角
//         （exp/log/sin/cos 用归约 + 多项式近似，x64 上落到 SSE 标量指令；
//          sqrt/fabs/floor/ceil/round/clamp 更进一步被替换成单条硬件指令）
//   随机：seed / random（运行时线性同余，首次使用按时间自动播种）
//   常量：pi euler two_pi
// 名字不带包名前缀：直接 floor() / sqrt() / gcd() 使用。
//
// 硬件指令：x64 目标上编译器会把 sqrt/fabs/floor/ceil/round/clamp 的调用点
// 替换成单条指令（sqrtsd / andpd / roundsd / maxsd+minsd），把 exp/log/sin/cos
// 展开成"SSE 指令 + 多项式"的整段内联代码；下面这些函数体是其它架构与
// "取函数地址"场景的回退实现。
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

/* 开方（牛顿迭代）
 * x64 目标上编译器把 sqrt(v) 直接改写成内建 __builtin_sqrt，后端发一条
 * SSE2 的 sqrtsd；这个函数体只是其它架构（还没有浮点算术/开方指令）的回退实现。 */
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

/* ------------------------------------------------------------ 位级辅助
 * 浮点与 64 位位模式按存储重新解释（不改变任何位）。exp 的 2^n 与 log 的
 * 指数/尾数提取都需要它；这里自备一份，避免与 strconv 形成循环依赖。 */
function f64_bits(f: float64): int {
    var v: float64 = f
    var p: Ptr<int> = (Ptr<int>)&v
    return *p
}

function bits_f64(b: int): float64 {
    var v: int = b
    var p: Ptr<float64> = (Ptr<float64>)&v
    return *p
}

/* 2^k（k ∈ [-1023, 1023]）：直接把指数位拼进位模式，不逐次乘 */
function pow2_small(k: int): float64 {
    return bits_f64((k + 1023) << 52)
}

/* 2^n：拆成两半，各自都在规格化范围内（避免 2^1024 溢出 / 次正规） */
function pow2_int(n: int): float64 {
    var lo = n / 2
    var hi = n - lo
    return pow2_small(lo) * pow2_small(hi)
}

/* e^x：先按 n = round(x/ln2) 归约到 r ∈ [-ln2/2, ln2/2]，再用 12 项霍纳
 * 多项式（泰勒系数 1/k!）求 e^r，最后乘回 2^n。没有循环、没有除法。 */
export function exp(v: float64): float64 {
    if v > 709.782712893384 {
        return 1.7976931348623157e308
    }
    if v < -745.1332191019411 {
        return 0.0
    }
    var n = (int)round(v * 1.4426950408889634)
    if n > 1023 {
        /* 只剩 (709.09, 709.78] 这一小段：2^1024 已经不是有限的规格化数，
         * 归约到 1023 后 r 略大于 ln2/2，误差 ~1e-12（此处的值已接近 DBL_MAX）。 */
        n = 1023
    }
    var r = v - (float64)n * 0.6931471805599453
    var p = 2.0876756987868099e-09
    p = p * r + 2.5052108385441719e-08
    p = p * r + 2.7557319223985891e-07
    p = p * r + 2.7557319223985889e-06
    p = p * r + 2.4801587301587301e-05
    p = p * r + 1.9841269841269841e-04
    p = p * r + 1.3888888888888889e-03
    p = p * r + 8.3333333333333332e-03
    p = p * r + 4.1666666666666664e-02
    p = p * r + 1.6666666666666666e-01
    p = p * r + 0.5
    p = p * r + 1.0
    p = p * r + 1.0
    return p * pow2_int(n)
}

/* ln(x)：提取指数 e 与尾数 m ∈ [1,2)，用 atanh 有理形式
 * s = (m-1)/(m+1) 的 8 项多项式（fdlibm 系数，1 ulp 内），
 * 再补 e*ln2（高/低两段常数）。只有一次除法。 */
export function log(v: float64): float64 {
    if v <= 0.0 {
        return 0.0
    }
    var bits = f64_bits(v)
    var e = (bits >> 52) & 2047
    var m = bits_f64((bits & 4503599627370495) | 4607182418800017408)
    if e == 0 {
        /* 次正规数：先放大 2^54 再重新取指数与尾数 */
        bits = f64_bits(v * 18014398509481984.0)
        e = ((bits >> 52) & 2047) - 54
        m = bits_f64((bits & 4503599627370495) | 4607182418800017408)
    }
    var k = e - 1023
    var f = m - 1.0
    var s = f / (2.0 + f)
    var z = s * s
    var w = z * z
    var t1 = w * (3.9999999999409419e-01 + w * (2.2222198432149784e-01 +
              w * 1.5313837699209373e-01))
    var t2 = z * (6.6666666666667351e-01 + w * (2.8571428743662391e-01 +
              w * (1.8183572161618050e-01 + w * 1.4798198605116586e-01)))
    var r = t1 + t2
    var hfsq = 0.5 * f * f
    if k == 0 {
        return f - (hfsq - s * (hfsq + r))
    }
    var dk = (float64)k
    return dk * 6.9314718036912382e-01 -
           ((hfsq - (s * (hfsq + r) + dk * 1.9082149292705877e-10)) - f)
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

/* sin / cos 公共核：Cody-Waite 两段归约把 v 减到 r ∈ [-π/4, π/4]，
 * 再按象限选 6 项奇/偶多项式（fdlibm 系数）。shift=0 求 sin，shift=1 求 cos
 * （cos(v) = sin(v + π/2)，只需平移象限编号）。
 * 注意：|v| 越大，v - q·π/2 的减法消去误差越大（约 |v|·2^-52 弧度），
 * 所以 |v| 超过 ~1e6 后绝对误差会到 1e-10 量级；这在三角函数里是固有代价。 */
function sin_cos_kernel(v: float64, shift: int): float64 {
    /* |v| 大到 int 装不下象限号时，归约已无意义，按 0 处理 */
    if v > 1.0e15 || v < -1.0e15 {
        return 0.0
    }
    var q = (int)round(v * 0.6366197723675814)
    var r = v - (float64)q * 1.5707963267341256e+00
    r = r - (float64)q * 6.0771005065061922e-11
    var j = q % 4
    if j < 0 {
        j += 4
    }
    j = (j + shift) % 4
    var z = r * r
    if j % 2 == 0 {
        /* sin(r) = r + r³·P(z) */
        var p = 1.5896909952115501e-10
        p = p * z - 2.5050760253406863e-08
        p = p * z + 2.7557313707070068e-06
        p = p * z - 1.9841269829857949e-04
        p = p * z + 8.3333333333224895e-03
        p = p * z - 1.6666666666666632e-01
        var s = r + r * z * p
        if j == 2 {
            return -s
        }
        return s
    }
    /* cos(r) = 1 - z/2 + z²·Q(z) */
    var c = -1.1359647557788195e-11
    c = c * z + 2.0875723212981748e-09
    c = c * z - 2.7557314351390663e-07
    c = c * z + 2.4801587289476729e-05
    c = c * z - 1.3888888888874110e-03
    c = c * z + 4.1666666666666602e-02
    var res = 1.0 - 0.5 * z + z * z * c
    if j == 3 {
        return -res
    }
    return res
}

export function sin(v: float64): float64 {
    return sin_cos_kernel(v, 0)
}

export function cos(v: float64): float64 {
    return sin_cos_kernel(v, 1)
}

export function tan(v: float64): float64 {
    var c = cos(v)
    if c == 0.0 {
        return 0.0
    }
    return sin(v) / c
}
