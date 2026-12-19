// 21 标准库 array_ext：数组工具集
function main(): void {
    var xs: Vector<int> = [5, 3, 9, 3, 1, 7]
    print("sum " + (string)arr_sum(xs))
    print("max " + (string)arr_max(xs) + " min " + (string)arr_min(xs))
    print("avg " + (string)arr_average(xs))
    print("sorted " + arr_joinInts(arr_sortedInts(xs), ","))
    print("reversed " + arr_joinInts(arr_reversedInts(xs), ","))
    print("unique " + arr_joinInts(arr_uniqueInts(xs), ","))
    print("slice(1,3) " + arr_joinInts(arr_slice(xs, 1, 3), ","))
    print("fill " + arr_joinInts(arr_fill(4, 0), ","))
    print("concat " + arr_joinInts(arr_concatInts([1, 2], [3, 4]), ","))
    print("rotate 2 " + arr_joinInts(arr_rotateInts(xs, 2), ","))
    print("countInRange 1..5 " + (string)arr_countInRange(xs, 1, 5))

    var sorted = arr_sortedInts(xs)
    print("binarySearch 9 -> " + (string)arr_binarySearchInt(sorted, 9))
    print("binarySearch 8 -> " + (string)arr_binarySearchInt(sorted, 8))

    var names: Vector<string> = ["pear", "apple", "orange"]
    print("sortedStr " + str_join(arr_sortedStr(names), ","))
    print("containsStr " + (string)arr_containsStr(names, "apple"))
    print("indexOfStr " + (string)arr_indexOfStr(names, "orange"))

    var fs: Vector<float> = [1.5, 2.25, 3.75]
    print("sumFloat " + (string)arr_sumFloat(fs))
    print("maxFloat " + (string)arr_maxFloat(fs) + " minFloat " + (string)arr_minFloat(fs))

    print("joinInts " + arr_joinInts([1, 2, 3], " | "))
}
