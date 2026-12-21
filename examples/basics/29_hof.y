// 29 高阶函数：lambda、函数类型形参、map/filter/reduce/sort


import "core"

function apply(a: int, b: int, op: function(int, int): int): int {
    return op(a, b)
}

function compose(f: function(int): int, g: function(int): int): function(int): int {
    return function(v: int): int { return f(g(v)) }
}

function main(): int {
    var xs = [1, 2, 3, 4, 5]
    /* 直接传 lambda */
    print(core.arr_join_ints(core.arr_map_int(xs, function(v: int): int { return v * v }), ","))
    print(core.arr_join_ints(core.arr_filter_int(xs, function(v: int): bool { return v % 2 == 1 }), ","))
    print(core.arr_reduce_int(xs, 0, function(a: int, v: int): int { return a + v }))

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
    core.arr_sort_ints_by(nums, function(a: int, b: int): bool { return a < b })
    print(core.arr_join_ints(nums, ","))

    /* 字符串高阶函数 */
    var ws = ["gamma", "alpha", "beta"]
    var initials = core.arr_map_str(ws, function(v: string): string { return v.substring(0, 1) })
    print(core.arr_reduce_str(initials, "", function(a: string, v: string): string { return a + v }))
    return 0
}
