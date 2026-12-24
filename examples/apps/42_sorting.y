// 42 排序算法集合：冒泡、选择、插入、归并、快速


import "core"

function bubbleSort(xs: Vector<int>): Vector<int> {
    var out = core.arr_copy_ints(xs)
    var n = out.length
    var i = 0
    while i < n - 1 {
        var j = 0
        while j < n - 1 - i {
            if out[j] > out[j + 1] {
                var t = out[j]
                out[j] = out[j + 1]
                out[j + 1] = t
            }
            j += 1
        }
        i += 1
    }
    return out
}

function selectionSort(xs: Vector<int>): Vector<int> {
    var out = core.arr_copy_ints(xs)
    var n = out.length
    var i = 0
    while i < n - 1 {
        var m = i
        var j = i + 1
        while j < n {
            if out[j] < out[m] {
                m = j
            }
            j += 1
        }
        if m != i {
            var t = out[i]
            out[i] = out[m]
            out[m] = t
        }
        i += 1
    }
    return out
}

function insertionSort(xs: Vector<int>): Vector<int> {
    var out = core.arr_copy_ints(xs)
    var i = 1
    while i < out.length {
        var key = out[i]
        var j = i - 1
        while j >= 0 && out[j] > key {
            out[j + 1] = out[j]
            j -= 1
        }
        out[j + 1] = key
        i += 1
    }
    return out
}

function mergeSorted(a: Vector<int>, b: Vector<int>): Vector<int> {
    var out: Vector<int> = []
    var i = 0
    var j = 0
    while i < a.length && j < b.length {
        if a[i] <= b[j] {
            out.push(a[i])
            i += 1
        } else {
            out.push(b[j])
            j += 1
        }
    }
    while i < a.length {
        out.push(a[i])
        i += 1
    }
    while j < b.length {
        out.push(b[j])
        j += 1
    }
    return out
}

function mergeSort(xs: Vector<int>): Vector<int> {
    if xs.length <= 1 {
        return core.arr_copy_ints(xs)
    }
    var mid = xs.length / 2
    var left = mergeSort(core.arr_slice(xs, 0, mid))
    var right = mergeSort(core.arr_slice(xs, mid, xs.length - mid))
    return mergeSorted(left, right)
}

function quickSort(xs: Vector<int>): Vector<int> {
    if xs.length <= 1 {
        return core.arr_copy_ints(xs)
    }
    var pivot = xs[xs.length / 2]
    var less: Vector<int> = []
    var equal: Vector<int> = []
    var more: Vector<int> = []
    for v in xs {
        if v < pivot {
            less.push(v)
        } else if v > pivot {
            more.push(v)
        } else {
            equal.push(v)
        }
    }
    var out = quickSort(less)
    for v in equal {
        out.push(v)
    }
    var tail = quickSort(more)
    for v in tail {
        out.push(v)
    }
    return out
}

function main() {
    var xs: Vector<int> = [9, 4, 7, 4, 1, 8, 2, 6, 5, 3, 0]
    print("原始   " + core.arr_join_ints(xs, ","))
    print("冒泡   " + core.arr_join_ints(bubbleSort(xs), ","))
    print("选择   " + core.arr_join_ints(selectionSort(xs), ","))
    print("插入   " + core.arr_join_ints(insertionSort(xs), ","))
    print("归并   " + core.arr_join_ints(mergeSort(xs), ","))
    print("快速   " + core.arr_join_ints(quickSort(xs), ","))
    print("库函数 " + core.arr_join_ints(core.arr_sorted_ints(xs), ","))
    print("原始未被修改 " + core.arr_join_ints(xs, ","))

    var sorted = quickSort(xs)
    var ok = true
    var i = 1
    while i < sorted.length {
        if sorted[i - 1] > sorted[i] {
            ok = false
        }
        i += 1
    }
    print("有序性校验 " + (string)ok)
}
