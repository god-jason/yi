// 54 async / await：async 函数调用即创建任务（Windows 上是一条新线程），
// await 等待任务结束并取回返回值。
// 无线程平台（Linux / 裸机）的任务入口同步执行：await 语义一致，只是没有并行。
async function sumTo(n: int): int {
    var s = 0
    var i = 1
    while i <= n {
        s += i
        i += 1
    }
    return s
}

async function greet(name: string): string {
    return "hello, " + name
}

async function average(a: float, b: float): float {
    return (a + b) / 2.0
}

async function ping(): void {
}

function main(): int {
    /* 先创建两个任务，再依次等待：Windows 上两条线程并行求和 */
    var t1 = sumTo(10)
    var t2 = sumTo(100)
    print(await t1)
    print(await t2)

    /* 字符串与浮点返回值 */
    print(await greet("yi"))
    print(await average(3.0, 4.0))

    /* void 任务与表达式内直接 await */
    await ping()
    print(await sumTo(5) + 1)
    return 0
}
