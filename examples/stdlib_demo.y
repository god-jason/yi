// ============================================================================
// 示例：使用 YI 标准库（modules/）
//   build/yi.exe examples/stdlib_demo.y \
//       modules/log/log.y modules/testing/testing.y \
//       modules/core/string_ext.y modules/core/array_ext.y \
//       modules/math/math_ext.y modules/fs/path.y modules/fs/file_ext.y \
//       modules/os/env.y modules/os/info.y modules/time/time_ext.y \
//       -o build/stdlib_demo.exe
// 注意：modules/fs/path.y 会自动带上 path_windows.y（Windows 目标），
//       modules/os/info.y 会自动带上 info_windows.y。
// ============================================================================

function main(): void {
    var log = new DefaultLogger("demo", LogLevel.DEBUG)
    log.info("标准库演示开始")

    // 字符串
    print("repeat     " + str_repeat("ab", 3))
    print("padLeft    " + str_pad_left("7", 4, "0"))
    print("hex        " + str_hex(48879, 4))
    print("count      " + (string)str_count("banana", "an"))
    print("join       " + str_join(["a", "b", "c"], "-"))
    print("reverse    " + str_reverse("YI"))
    print("trimLeft   '" + str_trim_left("   x") + "'")

    // 数组
    var xs: Vector<int> = [5, 1, 4, 2, 3]
    print("sum        " + (string)arr_sum(xs))
    print("max/min    " + (string)arr_max(xs) + "/" + (string)arr_min(xs))
    print("sorted     " + arr_join_ints(arr_sorted_ints(xs), ","))
    print("reversed   " + arr_join_ints(arr_reversed_ints(xs), ","))

    // 数学
    print("gcd(24,36) " + (string)gcd(24, 36))
    print("ipow(2,10) " + (string)ipow(2, 10))
    print("roundTo    " + (string)round_to(3.14159, 2))

    // 路径与平台
    print("path_join  " + path_join("modules", "core"))
    print("path_base  " + path_base("modules/fs/path.y"))
    print("path_ext   " + path_ext("modules/fs/path.y"))
    print("platform   " + summary())

    // 文件
    var dir = "build/tmp"
    file_ensure_dir_sync(dir)
    var p = path_join(dir, "demo.txt")
    file_write_text_sync(p, "第一行\n第二行\n第三行")
    print("lines      " + (string)file_line_count_sync(p))
    print("first      " + file_read_lines_sync(p)[0])
    file_remove_sync(p)

    // 时间
    print("now        " + format_now("%Y-%m-%d %H:%M:%S"))

    // 测试辅助
    var tr = new TestRun("标准库自检")
    tr.expectInt(arr_sum(xs), 15, "arr_sum")
    tr.expectStr(str_join(["x", "y"], "+"), "x+y", "str_join")
    tr.expectTrue(is_prime(97), "97 是素数")
    tr.expectContains(summary(), "pid=", "summary")
    if !tr.report() {
        log.error("标准库自检失败")
        exit(1)
    }
    log.info("标准库演示结束")
}
