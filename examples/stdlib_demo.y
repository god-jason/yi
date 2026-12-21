// ============================================================================
// 示例：使用 YI 标准库（modules/）
//   ./bin/y.exe examples/stdlib_demo.y -o build/stdlib_demo.exe
// 成员一律用「包名.」前缀：core.str_* / core.arr_* / math.* / fs.* / time.* /
// log.* / testing.* / os.*
// ============================================================================

import "core"
import "math"
import "fs"
import "os"
import "log"
import "time"
import "testing"

function main(): void {
    var lg = new log.DefaultLogger("demo", log.LogLevel.DEBUG)
    lg.info("标准库演示开始")

    // 字符串
    print("repeat     " + core.str_repeat("ab", 3))
    print("padLeft    " + core.str_pad_left("7", 4, "0"))
    print("hex        " + core.str_hex(48879, 4))
    print("count      " + (string)core.str_count("banana", "an"))
    print("join       " + core.str_join(["a", "b", "c"], "-"))
    print("reverse    " + core.str_reverse("YI"))
    print("trimLeft   '" + core.str_trim_left("   x") + "'")

    // 数组
    var xs: Vector<int> = [5, 1, 4, 2, 3]
    print("sum        " + (string)core.arr_sum(xs))
    print("max/min    " + (string)core.arr_max(xs) + "/" + (string)core.arr_min(xs))
    print("sorted     " + core.arr_join_ints(core.arr_sorted_ints(xs), ","))
    print("reversed   " + core.arr_join_ints(core.arr_reversed_ints(xs), ","))

    // 数学
    print("gcd(24,36) " + (string)math.gcd(24, 36))
    print("ipow(2,10) " + (string)math.ipow(2, 10))
    print("roundTo    " + (string)math.round_to(3.14159, 2))

    // 路径与平台
    print("path_join  " + fs.path_join("modules", "core"))
    print("path_base  " + fs.path_base("modules/fs/path.y"))
    print("path_ext   " + fs.path_ext("modules/fs/path.y"))
    print("cwd        " + os.cwd())

    // 文件
    var dir = "build/tmp"
    fs.file_ensure_dir_sync(dir)
    var p = fs.path_join(dir, "demo.txt")
    fs.file_write_text_sync(p, "第一行\n第二行\n第三行")
    print("lines      " + (string)fs.file_line_count_sync(p))
    print("first      " + fs.file_read_lines_sync(p)[0])
    fs.file_remove_sync(p)

    // 时间
    print("now        " + time.format_now("%Y-%m-%d %H:%M:%S"))

    // 测试辅助
    var tr = new testing.TestRun("标准库自检")
    tr.expectInt(core.arr_sum(xs), 15, "arr_sum")
    tr.expectStr(core.str_join(["x", "y"], "+"), "x+y", "str_join")
    tr.expectTrue(math.is_prime(97), "97 是素数")
    tr.expectContains(os.cwd(), os.cwd().substring(0, 1), "cwd 非空")
    if !tr.report() {
        log.error("标准库自检失败")
        os.exit(1)
    }
    lg.info("标准库演示结束")
}
