// 29 高阶函数：lambda、函数类型形参、map/filter/reduce/sort
function apply(a: int, b: int, op: function(int, int): int): int {
    return op(a, b)
}

function compose(f: function(int): int, g: function(int): int): function(int): int {
    return function(v: int): int { return f(g(v)) }
}

function main(): int {
    var xs = [1, 2, 3, 4, 5]
    /* 直接传 lambda */
    print(arr_joinInts(arr_mapInt(xs, function(v: int): int { return v * v }), ","))
    print(arr_joinInts(arr_filterInt(xs, function(v: int): bool { return v % 2 == 1 }), ","))
    print(arr_reduceInt(xs, 0, function(a: int, v: int): int { return a + v }))

    /* 函数类型的局部变量与形参 */
    var add = function(a: int, b: int): int { return a + b }
    print(apply(3, 4, add))
    print(apply(3, 4, function(a: int, b: int): int { return a * b }))

    /* 返回闭包（组合） */
    var inc = function(v: int): int { return v + 1 }
    var twice = function(v: int): int { return v * 2 }
    var both = compose(inc, twice)
    print(both(10))

    /* 自定义比较器排序 */
    var nums = [5, 2, 9, 1]
    arr_sortIntsBy(nums, function(a: int, b: int): bool { return a < b })
    print(arr_joinInts(nums, ","))

    /* 字符串高阶函数 */
    var ws = ["gamma", "alpha", "beta"]
    var initials = arr_mapStr(ws, function(v: string): string { return v.substring(0, 1) })
    print(arr_reduceStr(initials, "", function(a: string, v: string): string { return a + v }))
    return 0
}
