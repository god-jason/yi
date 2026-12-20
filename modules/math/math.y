// ============================================================================
// YI 标准库 —— math
//
// C 库风格的数学接口（原先运行时里的 rt_math_* 已删除，全部并入本包）。
// 与平台无关的部分在本文件；与 libm 对应的超越函数按目标平台提供：
//   math_windows.y  C 运行时（msvcrt）同名导出
//   math_unix.y     Linux/darwin：纯 YI 实现（牛顿迭代 + 级数）
//   math_none.y     裸机：纯 YI 实现
//
// 对外统一接口（名字以 math_ 前缀）：
//   math_abs / math_min / math_max / math_clamp         整数
//   math_round                                          四舍五入（半数远离 0）
//   math_random / math_seed                             随机数
//   math_floor / math_ceil / math_sqrt / math_fabs      取整/开方/绝对值
//   math_pow / math_exp / math_log / math_log10         幂与指数/对数
//   math_sin / math_cos / math_tan                      三角函数
// ============================================================================

export function math_abs(v: int): int {
    if v < 0 {
        return -v
    }
    return v
}

export function math_min(a: int, b: int): int {
    if a < b {
        return a
    }
    return b
}

export function math_max(a: int, b: int): int {
    if a > b {
        return a
    }
    return b
}

/* 四舍五入：+0.5 后向下取整（负数同样成立，等价 C 的 round 远离 0） */
export function math_round(v: float): float {
    return math_floor(v + 0.5)
}

export function math_clamp(v: float, lo: float, hi: float): float {
    if v < lo {
        return lo
    }
    if v > hi {
        return hi
    }
    return v
}

/* 随机数种子（不调用时首次 math_random 会按时间自动播种） */
export var g_math_seeded: int = 0

export function math_seed(s: int): void {
    rt_rand_seed(s)
    g_math_seeded = 1
}

/* [0,1) 的伪随机浮点 */
export function math_random(): float {
    if g_math_seeded == 0 {
        g_math_seeded = 1
        rt_rand_seed(rt_time_seconds())
    }
    return (float)rt_rand_next() / 2147483647.0
}
