// ============================================================================
// YI 标准库 —— core/array_ext
// 数组/序列工具（平台无关），名字以 arr_ 前缀。
// ============================================================================

function arr_sum(xs: Array<int>): int {
    var total = 0
    for v in xs {
        total += v
    }
    return total
}

function arr_max(xs: Array<int>): int {
    if xs.length == 0 {
        return 0
    }
    var best = xs[0]
    var i = 1
    while i < xs.length {
        if xs[i] > best {
            best = xs[i]
        }
        i += 1
    }
    return best
}

function arr_min(xs: Array<int>): int {
    if xs.length == 0 {
        return 0
    }
    var best = xs[0]
    var i = 1
    while i < xs.length {
        if xs[i] < best {
            best = xs[i]
        }
        i += 1
    }
    return best
}

function arr_average(xs: Array<int>): float {
    if xs.length == 0 {
        return 0.0
    }
    return (float)arr_sum(xs) / (float)xs.length
}

function arr_joinInts(xs: Array<int>, sep: string): string {
    var out = ""
    var i = 0
    while i < xs.length {
        if i > 0 {
            out = out + sep
        }
        out = out + (string)xs[i]
        i += 1
    }
    return out
}

function arr_containsStr(xs: Array<string>, s: string): bool {
    var i = 0
    while i < xs.length {
        if xs[i] == s {
            return true
        }
        i += 1
    }
    return false
}

function arr_indexOfStr(xs: Array<string>, s: string): int {
    var i = 0
    while i < xs.length {
        if xs[i] == s {
            return i
        }
        i += 1
    }
    return -1
}

/* 反转并返回新数组（不修改入参） */
function arr_reversedInts(xs: Array<int>): Array<int> {
    var out: Array<int> = []
    var i = xs.length - 1
    while i >= 0 {
        out.add(xs[i])
        i -= 1
    }
    return out
}

/* 排序：插入排序，升序 */
function arr_sortedInts(xs: Array<int>): Array<int> {
    var out: Array<int> = []
    var i = 0
    while i < xs.length {
        var v = xs[i]
        var pos = out.length
        var k = 0
        while k < out.length {
            if v < out[k] {
                pos = k
                break
            }
            k += 1
        }
        out.insert(pos, v)
        i += 1
    }
    return out
}

/* 区间计数：值落在 [lo, hi] 的元素个数 */
function arr_countInRange(xs: Array<int>, lo: int, hi: int): int {
    var n = 0
    for v in xs {
        if v >= lo && v <= hi {
            n += 1
        }
    }
    return n
}
