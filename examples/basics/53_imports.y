// 53 模块导入：
//   import "相对路径.y"              把源文件并入编译单元（./ ../ 或 .y 结尾）
//   import "包路径"                 整包导入，写 包名.名字
//   import "包路径" as 别名         模块别名，写 别名.名字
// 包路径先查当前工程的 modules/，再查编译器目录的 modules/；子包用 / 间隔。
import "lib/imp_util.y"
import "core" as c

function main(): int {
    /* 文件导入：直接调用被导入文件里的函数 */
    print(imp_twice(21))
    print(imp_sum3(1, 2, 3))
    print(imp_join("a", "b"))

    /* 模块别名：c 指向 modules/core 包 */
    print(c.arr_sum([1, 2, 3, 4]))
    print(c.arr_max([5, 2, 9]))
    print(c.arr_join_ints([7, 8], "-"))
    return 0
}
