// 29 高阶函数：lambda、函数类型形参、map/filter/reduce/sort


import "core"

function apply(a: int, b: int, op: function(int, int): int): int {
    return op(a, b)
}

function composeApply(f: function(int): int, g: function(int): int, v: int): int {
    return f(g(v))
}

function main(): int {
    var xs = [1, 2, 3, 4, 5]
    /* 直接传 lambda */
    print(core.arr_join_ints(core.arr_map_int(xs, (v) => v * v), ","))
    print(core.arr_join_ints(core.arr_filter_int(xs, (v) => v % 2 == 1), ","))
    print(core.arr_reduce_int(xs, 0, (a, v) => a + v))

    /* lambda 作为接口实参传给函数类型形参 */
    print(apply(3, 4, (a, b) => a + b))
    print(apply(3, 4, (a, b) => a * b))

    /* 组合：两个 lambda 作为实参传给接收函数类型形参的接口 */
    print(composeApply((v) => v + 1, (v) => v * 2, 10))

    /* 自定义比较器排序 */
    var nums = [5, 2, 9, 1]
    core.arr_sort_ints_by(nums, (a, b) => a < b)
    print(core.arr_join_ints(nums, ","))

    /* 字符串高阶函数 */
    var ws = ["gamma", "alpha", "beta"]
    var initials = core.arr_map_str(ws, (v) => v.substring(0, 1))
    print(core.arr_reduce_str(initials, "", (a, v) => a + v))
    return 0
}
