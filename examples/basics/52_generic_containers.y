// 52 泛型容器组合：泛型函数返回 Array<U>/Map<K,V>，泛型形参是函数类型
// 编译器按调用点类型实参单态化（克隆一份具体类型的函数体），
// 因此 Array<U> 的元素与调用点的 Element 类型一致，可以直接使用。
function gmap<T, U>(xs: Array<T>, f: function(T): U): Array<U> {
    var out: Array<U> = []
    for x in xs {
        out.add(f(x))
    }
    return out
}

function gfilter<T>(xs: Array<T>, f: function(T): bool): Array<T> {
    var out: Array<T> = []
    for x in xs {
        if f(x) {
            out.add(x)
        }
    }
    return out
}

function greduce<T, U>(xs: Array<T>, init: U, f: function(U, T): U): U {
    var acc = init
    for x in xs {
        acc = f(acc, x)
    }
    return acc
}

/* 嵌套：数组的数组 */
function flatten<T>(xs: Array<Array<T>>): Array<T> {
    var out: Array<T> = []
    for inner in xs {
        for v in inner {
            out.add(v)
        }
    }
    return out
}

/* 泛型 + Map 值类型 */
function zipToMap<K, V>(keys: Array<K>, vals: Array<V>): Map<K, V> {
    var m: Map<K, V> = {}
    var i = 0
    while i < keys.length && i < vals.length {
        m[keys[i]] = vals[i]
        i += 1
    }
    return m
}

function main(): int {
    var xs = [1, 2, 3, 4]
    var ys = gmap(xs, function(v: int): int { return v * 10 })
    print(arr_joinInts(ys, ","))
    var ev = gfilter(xs, function(v: int): bool { return v % 2 == 0 })
    print(arr_joinInts(ev, ","))
    print(greduce(xs, 0, function(a: int, v: int): int { return a + v }))

    var ws = ["a", "bb", "ccc"]
    var lens = gmap(ws, function(s: string): int { return s.length })
    print(arr_joinInts(lens, "-"))
    var upper = gmap(ws, function(s: string): string { return s + "!" })
    print(arr_reduceStr(upper, "", function(a: string, v: string): string { return a + v }))

    var grid: Array<Array<int>> = [[1, 2], [3], [4, 5, 6]]
    print(arr_joinInts(flatten(grid), ","))

    var m = zipToMap(["x", "y"], [7, 8])
    print((string)m["x"] + " " + (string)m["y"])
    return 0
}
