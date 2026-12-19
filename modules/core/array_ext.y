// ============================================================================
// YI 标准库 —— core/array_ext
// 数组/序列工具（平台无关），名字以 arr_ 前缀。
// ============================================================================

export function arr_sum(xs: Vector<int>): int {
    var total = 0
    for v in xs {
        total += v
    }
    return total
}

export function arr_max(xs: Vector<int>): int {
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

export function arr_min(xs: Vector<int>): int {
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

export function arr_average(xs: Vector<int>): float {
    if xs.length == 0 {
        return 0.0
    }
    return (float)arr_sum(xs) / (float)xs.length
}

export function arr_joinInts(xs: Vector<int>, sep: string): string {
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

export function arr_containsStr(xs: Vector<string>, s: string): bool {
    var i = 0
    while i < xs.length {
        if xs[i] == s {
            return true
        }
        i += 1
    }
    return false
}

export function arr_indexOfStr(xs: Vector<string>, s: string): int {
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
export function arr_reversedInts(xs: Vector<int>): Vector<int> {
    var out: Vector<int> = []
    var i = xs.length - 1
    while i >= 0 {
        out.add(xs[i])
        i -= 1
    }
    return out
}

/* 排序：插入排序，升序 */
export function arr_sortedInts(xs: Vector<int>): Vector<int> {
    var out: Vector<int> = []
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
export function arr_countInRange(xs: Vector<int>, lo: int, hi: int): int {
    var n = 0
    for v in xs {
        if v >= lo && v <= hi {
            n += 1
        }
    }
    return n
}

/* 复制一份整数数组 */
export function arr_copyInts(xs: Vector<int>): Vector<int> {
    var out: Vector<int> = []
    for v in xs {
        out.add(v)
    }
    return out
}

/* n 个 v 的数组 */
export function arr_fill(n: int, v: int): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i < n {
        out.add(v)
        i += 1
    }
    return out
}

/* 截取 [start, start+cnt) 的子数组（越界自动裁剪） */
export function arr_slice(xs: Vector<int>, start: int, cnt: int): Vector<int> {
    var out: Vector<int> = []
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
export function arr_uniqueInts(xs: Vector<int>): Vector<int> {
    var out: Vector<int> = []
    for v in xs {
        if out.indexOf(v) < 0 {
            out.add(v)
        }
    }
    return out
}

export function arr_findInt(xs: Vector<int>, v: int): int {
    return xs.indexOf(v)
}

export function arr_concatInts(a: Vector<int>, b: Vector<int>): Vector<int> {
    var out: Vector<int> = []
    for v in a {
        out.add(v)
    }
    for v in b {
        out.add(v)
    }
    return out
}

/* 有序数组二分查找，返回下标或 -1 */
export function arr_binarySearchInt(sorted: Vector<int>, v: int): int {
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

export function arr_sumFloat(xs: Vector<float>): float {
    var total = 0.0
    for v in xs {
        total += v
    }
    return total
}

export function arr_maxFloat(xs: Vector<float>): float {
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

export function arr_minFloat(xs: Vector<float>): float {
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
export function arr_sortedStr(xs: Vector<string>): Vector<string> {
    var out: Vector<string> = []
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
export function arr_rotateInts(xs: Vector<int>, k: int): Vector<int> {
    var n = xs.length
    var out: Vector<int> = []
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

/* 高阶函数：map / filter / reduce（int 与 string 两个常用实例） */
export function arr_mapInt(xs: Vector<int>, f: function(int): int): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i < xs.length {
        out.add(f(xs[i]))
        i += 1
    }
    return out
}

export function arr_filterInt(xs: Vector<int>, f: function(int): bool): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i < xs.length {
        if f(xs[i]) {
            out.add(xs[i])
        }
        i += 1
    }
    return out
}

export function arr_reduceInt(xs: Vector<int>, init: int, f: function(int, int): int): int {
    var acc = init
    var i = 0
    while i < xs.length {
        acc = f(acc, xs[i])
        i += 1
    }
    return acc
}

export function arr_eachInt(xs: Vector<int>, f: function(int): void): void {
    var i = 0
    while i < xs.length {
        f(xs[i])
        i += 1
    }
}

export function arr_mapStr(xs: Vector<string>, f: function(string): string): Vector<string> {
    var out: Vector<string> = []
    var i = 0
    while i < xs.length {
        out.add(f(xs[i]))
        i += 1
    }
    return out
}

export function arr_filterStr(xs: Vector<string>, f: function(string): bool): Vector<string> {
    var out: Vector<string> = []
    var i = 0
    while i < xs.length {
        if f(xs[i]) {
            out.add(xs[i])
        }
        i += 1
    }
    return out
}

export function arr_reduceStr(xs: Vector<string>, init: string, f: function(string, string): string): string {
    var acc = init
    var i = 0
    while i < xs.length {
        acc = f(acc, xs[i])
        i += 1
    }
    return acc
}

/* 原地排序（比较函数返回 true 表示 a 应排在 b 前），插入排序，稳定 */
export function arr_sortIntsBy(xs: Vector<int>, less: function(int, int): bool): void {
    var i = 1
    while i < xs.length {
        var v = xs[i]
        var j = i - 1
        while j >= 0 && less(v, xs[j]) {
            xs[j + 1] = xs[j]
            j -= 1
        }
        xs[j + 1] = v
        i += 1
    }
}


