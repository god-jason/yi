// ============================================================================
// YI 标准库 —— core/sort_ext
//
// 排序与二分查找（平台无关，插入排序实现，稳定且结果确定；原 sort 包已并入 core）：
//   arr_sort / arr_sort_in_place / arr_sort_desc     整数
//   arr_sort_floats / arr_sort_floats_in_place                 浮点
//   arr_sort_strings / arr_sort_strings_in_place / arr_sort_strings_desc  字符串
//   arr_sort_by / arr_sort_strings_by                     自定义比较
//   arr_binary_search / arr_binary_search_str 二分查找
//   arr_is_sorted / arr_is_sorted_str         有序判定
//
// 名字以 arr_ 前缀（与 core 的其他数组工具一致）；in_place 版本原地修改并返回 void。
// ============================================================================

function arr_insert(xs: Vector<int>, v: int): void {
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

function arr_insert_str(xs: Vector<string>, v: string): void {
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
export function arr_sort(xs: Vector<int>): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    while i < xs.length {
        arr_insert(out, xs[i])
        i += 1
    }
    return out
}

/* 原地升序 */
export function arr_sort_in_place(xs: Vector<int>): void {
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
export function arr_sort_desc(xs: Vector<int>): Vector<int> {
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
export function arr_sort_floats(xs: Vector<float>): Vector<float> {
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

export function arr_sort_floats_in_place(xs: Vector<float>): void {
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
export function arr_sort_strings(xs: Vector<string>): Vector<string> {
    var out: Vector<string> = []
    var i = 0
    while i < xs.length {
        arr_insert_str(out, xs[i])
        i += 1
    }
    return out
}

export function arr_sort_strings_in_place(xs: Vector<string>): void {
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

export function arr_sort_strings_desc(xs: Vector<string>): Vector<string> {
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
export function arr_sort_by(xs: Vector<int>, less: function(int, int): bool): void {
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

export function arr_sort_strings_by(xs: Vector<string>, less: function(string, string): bool): void {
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
export function arr_binary_search(sorted: Vector<int>, v: int): int {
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
export function arr_lower_bound(sorted: Vector<int>, v: int): int {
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

export function arr_binary_search_str(sorted: Vector<string>, v: string): int {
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

export function arr_is_sorted(xs: Vector<int>): bool {
    var i = 1
    while i < xs.length {
        if xs[i] < xs[i - 1] {
            return false
        }
        i += 1
    }
    return true
}

export function arr_is_sorted_str(xs: Vector<string>): bool {
    var i = 1
    while i < xs.length {
        if xs[i] < xs[i - 1] {
            return false
        }
        i += 1
    }
    return true
}
