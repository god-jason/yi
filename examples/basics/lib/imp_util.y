// import 示例：被导入的库（由 import "lib/imp_util.y" 并入编译单元）
function imp_twice(x: int): int {
    return x * 2
}

function imp_sum3(a: int, b: int, c: int): int {
    return a + b + c
}

function imp_join(a: string, b: string): string {
    return a + "+" + b
}
