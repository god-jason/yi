// 21 标准库 array_ext：数组工具集
function main(): void {
    var xs: Vector<int> = [5, 3, 9, 3, 1, 7]
    print("sum " + (string)arr_sum(xs))
    print("max " + (string)arr_max(xs) + " min " + (string)arr_min(xs))
    print("avg " + (string)arr_average(xs))
    print("sorted " + arr_join_ints(arr_sorted_ints(xs), ","))
    print("reversed " + arr_join_ints(arr_reversed_ints(xs), ","))
    print("unique " + arr_join_ints(arr_unique_ints(xs), ","))
    print("slice(1,3) " + arr_join_ints(arr_slice(xs, 1, 3), ","))
    print("fill " + arr_join_ints(arr_fill(4, 0), ","))
    print("concat " + arr_join_ints(arr_concat_ints([1, 2], [3, 4]), ","))
    print("rotate 2 " + arr_join_ints(arr_rotate_ints(xs, 2), ","))
    print("countInRange 1..5 " + (string)arr_count_in_range(xs, 1, 5))

    var sorted = arr_sorted_ints(xs)
    print("binarySearch 9 -> " + (string)arr_binary_search_int(sorted, 9))
    print("binarySearch 8 -> " + (string)arr_binary_search_int(sorted, 8))

    var names: Vector<string> = ["pear", "apple", "orange"]
    print("sortedStr " + str_join(arr_sorted_str(names), ","))
    print("containsStr " + (string)arr_contains_str(names, "apple"))
    print("indexOfStr " + (string)arr_index_of_str(names, "orange"))

    var fs: Vector<float> = [1.5, 2.25, 3.75]
    print("sumFloat " + (string)arr_sum_float(fs))
    print("maxFloat " + (string)arr_max_float(fs) + " minFloat " + (string)arr_min_float(fs))

    print("joinInts " + arr_join_ints([1, 2, 3], " | "))
}
