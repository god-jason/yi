// 53 模块导入：
//   import "相对路径"    把源文件并入编译单元（驱动阶段递归展开）
//   import 包 as 别名    以 别名.名字 访问包内符号（标准库 modules/<包>）
//   import 包 { a, b }   选择性导入（校验名字确实存在于该包）
import "lib/imp_util.y"
import core as c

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
