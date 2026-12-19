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

/* 复制一份整数数组 */
function arr_copyInts(xs: Array<int>): Array<int> {
    var out: Array<int> = []
    for v in xs {
        out.add(v)
    }
    return out
}

/* n 个 v 的数组 */
function arr_fill(n: int, v: int): Array<int> {
    var out: Array<int> = []
    var i = 0
    while i < n {
        out.add(v)
        i += 1
    }
    return out
}

/* 截取 [start, start+cnt) 的子数组（越界自动裁剪） */
function arr_slice(xs: Array<int>, start: int, cnt: int): Array<int> {
    var out: Array<int> = []
    var s = start
    var n = cnt
    if s < 0 {
        s = 0
    }
    if n < 0 {
        n = 0
    }
    if s + n > xs.length {
        n = xs.length - s
    }
    var i = 0
    while i < n {
        out.add(xs[s + i])
        i += 1
    }
    return out
}

/* 去重（保持首次出现的顺序） */
function arr_uniqueInts(xs: Array<int>): Array<int> {
    var out: Array<int> = []
    for v in xs {
        if out.indexOf(v) < 0 {
            out.add(v)
        }
    }
    return out
}

function arr_findInt(xs: Array<int>, v: int): int {
    return xs.indexOf(v)
}

function arr_concatInts(a: Array<int>, b: Array<int>): Array<int> {
    var out: Array<int> = []
    for v in a {
        out.add(v)
    }
    for v in b {
        out.add(v)
    }
    return out
}

/* 有序数组二分查找，返回下标或 -1 */
function arr_binarySearchInt(sorted: Array<int>, v: int): int {
    var lo = 0
    var hi = sorted.length - 1
    while lo <= hi {
        var mid = (lo + hi) / 2
        if sorted[mid] == v {
            return mid
        }
        if sorted[mid] < v {
            lo = mid + 1
        } else {
            hi = mid - 1
        }
    }
    return -1
}

function arr_sumFloat(xs: Array<float>): float {
    var total = 0.0
    for v in xs {
        total += v
    }
    return total
}

function arr_maxFloat(xs: Array<float>): float {
    if xs.length == 0 {
        return 0.0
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

function arr_minFloat(xs: Array<float>): float {
    if xs.length == 0 {
        return 0.0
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

/* 字符串数组排序（插入排序，字典序） */
function arr_sortedStr(xs: Array<string>): Array<string> {
    var out: Array<string> = []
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

/* 原地旋转：把前 k 个元素挪到末尾 */
function arr_rotateInts(xs: Array<int>, k: int): Array<int> {
    var n = xs.length
    var out: Array<int> = []
    if n == 0 {
        return out
    }
    var step = k % n
    if step < 0 {
        step += n
    }
    var i = 0
    while i < n {
        out.add(xs[(step + i) % n])
        i += 1
    }
    return out
}

