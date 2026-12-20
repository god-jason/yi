// ============================================================================
// YI 标准库 —— math（Windows 平台）
//
// libm 对应接口直接转发到 msvcrt 同名导出（与 C 库结果完全一致）。
// ============================================================================

extern function floor(x: float): float
extern function ceil(x: float): float
extern function sqrt(x: float): float
extern function fabs(x: float): float
extern function pow(x: float, y: float): float
extern function exp(x: float): float
extern function log(x: float): float
extern function log10(x: float): float
extern function sin(x: float): float
extern function cos(x: float): float
extern function tan(x: float): float

export function math_floor(v: float): float {
    return floor(v)
}

export function math_ceil(v: float): float {
    return ceil(v)
}

export function math_sqrt(v: float): float {
    return sqrt(v)
}

export function math_fabs(v: float): float {
    return fabs(v)
}

export function math_pow(a: float, b: float): float {
    return pow(a, b)
}

export function math_exp(v: float): float {
    return exp(v)
}

export function math_log(v: float): float {
    return log(v)
}

export function math_log10(v: float): float {
    return log10(v)
}

export function math_sin(v: float): float {
    return sin(v)
}

export function math_cos(v: float): float {
    return cos(v)
}

export function math_tan(v: float): float {
    return tan(v)
}
