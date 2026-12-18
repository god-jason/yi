// 最小示例：用正式编译器 yi 编译并运行
//   build/yi.exe examples/hello.y -o build/hello.exe
function main(): void {
    print("hello, YI!")

    var total = 0
    for i in 1..=10 {
        total += i
    }
    print("1..10 =", total)
}
