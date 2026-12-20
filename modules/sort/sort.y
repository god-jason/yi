// ============================================================================
// YI 标准库 —— sort
//
// 排序与二分查找（平台无关，插入排序实现，稳定且结果确定）：
//   sort_ints / sort_intsInPlace / sort_intsDesc     整数
//   sort_floats / sort_floatsInPlace                 浮点
//   sort_strings / sort_stringsInPlace / sort_stringsDesc  字符串
//   sort_intsBy / sort_stringsBy                     自定义比较
//   sort_binarySearchInts / sort_binarySearchStrings 二分查找
//   sort_isSortedInts / sort_isSortedStrings         有序判定
//
// 所有名字以 sort_ 前缀；InPlace 版本原地修改并返回 void。
// ============================================================================

function sort_insertInt(xs: Vector<int>, v: int): void {
    var pos = xs.length
    var k = 0
    while k < xs.length {
        if v < xs[k] {
            pos = k
            break
        }
        k += 1
    }
    xs.insert(pos, v)
}

function sort_insertString(xs: Vector<string>, v: string): void {
    var pos = xs.length
    var k = 0
    while k < xs.length {
        if v < xs[k] {
            pos = k
            break
        }
        k += 1
    }
    xs.insert(pos, v)
}

/* 返回新的升序整数数组 */
export function sort_ints(xs: Vector<int>): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i < xs.length {
        sort_insertInt(out, xs[i])
        i += 1
    }
    return out
}

/* 原地升序 */
export function sort_intsInPlace(xs: Vector<int>): void {
    var i = 1
    while i < xs.length {
        var v = xs[i]
        var j = i - 1
        while j >= 0 && v < xs[j] {
            xs[j + 1] = xs[j]
            j -= 1
        }
        xs[j + 1] = v
        i += 1
    }
}

/* 降序 */
export function sort_intsDesc(xs: Vector<int>): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i < xs.length {
        var v = xs[i]
        var pos = out.length
        var k = 0
        while k < out.length {
            if v > out[k] {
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

/* 返回新的升序浮点数组 */
export function sort_floats(xs: Vector<float>): Vector<float> {
    var out: Vector<float> = []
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

export function sort_floatsInPlace(xs: Vector<float>): void {
    var i = 1
    while i < xs.length {
        var v = xs[i]
        var j = i - 1
        while j >= 0 && v < xs[j] {
            xs[j + 1] = xs[j]
            j -= 1
        }
        xs[j + 1] = v
        i += 1
    }
}

/* 返回新的升序字符串数组（字典序） */
export function sort_strings(xs: Vector<string>): Vector<string> {
    var out: Vector<string> = []
    var i = 0
    while i < xs.length {
        sort_insertString(out, xs[i])
        i += 1
    }
    return out
}

export function sort_stringsInPlace(xs: Vector<string>): void {
    var i = 1
    while i < xs.length {
        var v = xs[i]
        var j = i - 1
        while j >= 0 && v < xs[j] {
            xs[j + 1] = xs[j]
            j -= 1
        }
        xs[j + 1] = v
        i += 1
    }
}

export function sort_stringsDesc(xs: Vector<string>): Vector<string> {
    var out: Vector<string> = []
    var i = 0
    while i < xs.length {
        var v = xs[i]
        var pos = out.length
        var k = 0
        while k < out.length {
            if v > out[k] {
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

/* 自定义比较（less(a,b) 为 true 表示 a 排在 b 前） */
export function sort_intsBy(xs: Vector<int>, less: function(int, int): bool): void {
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

export function sort_stringsBy(xs: Vector<string>, less: function(string, string): bool): void {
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

/* 有序数组二分查找，返回下标（找不到 -1） */
export function sort_binarySearchInts(sorted: Vector<int>, v: int): int {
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

/* 有序数组的插入点（第一个 >= v 的下标） */
export function sort_lowerBoundInts(sorted: Vector<int>, v: int): int {
    var lo = 0
    var hi = sorted.length
    while lo < hi {
        var mid = (lo + hi) / 2
        if sorted[mid] < v {
            lo = mid + 1
        } else {
            hi = mid
        }
    }
    return lo
}

export function sort_binarySearchStrings(sorted: Vector<string>, v: string): int {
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

export function sort_isSortedInts(xs: Vector<int>): bool {
    var i = 1
    while i < xs.length {
        if xs[i] < xs[i - 1] {
            return false
        }
        i += 1
    }
    return true
}

export function sort_isSortedStrings(xs: Vector<string>): bool {
    var i = 1
    while i < xs.length {
        if xs[i] < xs[i - 1] {
            return false
        }
        i += 1
    }
    return true
}
