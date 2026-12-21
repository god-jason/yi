// 21 标准库 array_ext：数组工具集


import "core"

function main(): void {
    var xs: Vector<int> = [5, 3, 9, 3, 1, 7]
    print("sum " + (string)core.arr_sum(xs))
    print("max " + (string)core.arr_max(xs) + " min " + (string)core.arr_min(xs))
    print("avg " + (string)core.arr_average(xs))
    print("sorted " + core.arr_join_ints(core.arr_sorted_ints(xs), ","))
    print("reversed " + core.arr_join_ints(core.arr_reversed_ints(xs), ","))
    print("unique " + core.arr_join_ints(core.arr_unique_ints(xs), ","))
    print("slice(1,3) " + core.arr_join_ints(core.arr_slice(xs, 1, 3), ","))
    print("fill " + core.arr_join_ints(core.arr_fill(4, 0), ","))
    print("concat " + core.arr_join_ints(core.arr_concat_ints([1, 2], [3, 4]), ","))
    print("rotate 2 " + core.arr_join_ints(core.arr_rotate_ints(xs, 2), ","))
    print("countInRange 1..5 " + (string)core.arr_count_in_range(xs, 1, 5))

    var sorted = core.arr_sorted_ints(xs)
    print("binarySearch 9 -> " + (string)core.arr_binary_search_int(sorted, 9))
    print("binarySearch 8 -> " + (string)core.arr_binary_search_int(sorted, 8))

    var names: Vector<string> = ["pear", "apple", "orange"]
    print("sortedStr " + core.str_join(core.arr_sorted_str(names), ","))
    print("containsStr " + (string)core.arr_contains_str(names, "apple"))
    print("indexOfStr " + (string)core.arr_index_of_str(names, "orange"))

    var fs: Vector<float> = [1.5, 2.25, 3.75]
    print("sumFloat " + (string)core.arr_sum_float(fs))
    print("maxFloat " + (string)core.arr_max_float(fs) + " minFloat " + (string)core.arr_min_float(fs))

    print("joinInts " + core.arr_join_ints([1, 2, 3], " | "))
}
