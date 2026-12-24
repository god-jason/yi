// 52 泛型容器组合：泛型函数返回 Vector<U>/Map<K,V>，泛型形参是函数类型
// 编译器按调用点类型实参单态化（克隆一份具体类型的函数体），
// 因此 Vector<U> 的元素与调用点的 Element 类型一致，可以直接使用。


import "core"

function gmap<T, U>(xs: Vector<T>, f: function(T): U): Vector<U> {
    var out: Vector<U> = []
    for x in xs {
        out.push(f(x))
    }
    return out
}

function gfilter<T>(xs: Vector<T>, f: function(T): bool): Vector<T> {
    var out: Vector<T> = []
    for x in xs {
        if f(x) {
            out.push(x)
        }
    }
    return out
}

function greduce<T, U>(xs: Vector<T>, init: U, f: function(U, T): U): U {
    var acc = init
    for x in xs {
        acc = f(acc, x)
    }
    return acc
}

/* 嵌套：数组的数组 */
function flatten<T>(xs: Vector<Vector<T>>): Vector<T> {
    var out: Vector<T> = []
    for inner in xs {
        for v in inner {
            out.push(v)
        }
    }
    return out
}

/* 泛型 + Map 值类型 */
function zipToMap<K, V>(keys: Vector<K>, vals: Vector<V>): Map<K, V> {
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
    print(core.arr_join_ints(ys, ","))
    var ev = gfilter(xs, function(v: int): bool { return v % 2 == 0 })
    print(core.arr_join_ints(ev, ","))
    print(greduce(xs, 0, function(a: int, v: int): int { return a + v }))

    var ws = ["a", "bb", "ccc"]
    var lens = gmap(ws, function(s: string): int { return s.length })
    print(core.arr_join_ints(lens, "-"))
    var upper = gmap(ws, function(s: string): string { return s + "!" })
    print(core.arr_reduce_str(upper, "", function(a: string, v: string): string { return a + v }))

    var grid: Vector<Vector<int>> = [[1, 2], [3], [4, 5, 6]]
    print(core.arr_join_ints(flatten(grid), ","))

    var m = zipToMap(["x", "y"], [7, 8])
    print((string)m["x"] + " " + (string)m["y"])
    return 0
}
