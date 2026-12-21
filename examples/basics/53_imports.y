// 53 模块导入（ES6 形式）：
//   import "相对路径.y"                  把源文件并入编译单元（./ ../ 或 .y 结尾）
//   import * as 别名 from "包路径"       以 别名.名字 访问包内符号
//   import { a, b } from "包路径"        具名导入（裸名直接可用）
// 包路径先查当前工程的 modules/，再查编译器目录的 modules/；子包用 / 间隔。
import "lib/imp_util.y"
import * as c from "core"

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
