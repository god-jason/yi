// 06 函数：普通函数、返回值、多参数、无返回值、递归
function add(a: int, b: int): int {
    return a + b
}

function maxOf3(a: int, b: int, c: int): int {
    var m = a
    if b > m {
        m = b
    }
    if c > m {
        m = c
    }
    return m
}

function greet(name: string): void {
    print("你好，" + name)
}

function factorial(n: int): int {
    if n <= 1 {
        return 1
    }
    return n * factorial(n - 1)
}

function fib(n: int): int {
    if n < 2 {
        return n
    }
    return fib(n - 1) + fib(n - 2)
}

function isEven(n: int): bool {
    return n % 2 == 0
}

function main(): void {
    print("add=" + (string)add(3, 4))
    print("maxOf3=" + (string)maxOf3(9, 2, 7))
    greet("YI")
    print("5!=" + (string)factorial(5))
    print("fib(10)=" + (string)fib(10))
    print("isEven(8)=" + (string)isEven(8))
    print("嵌套调用=" + (string)add(add(1, 2), add(3, 4)))
}
