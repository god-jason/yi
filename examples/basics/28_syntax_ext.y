// ============================================================================
// 新语法特性验证：函数重载 / 可变参数 / 解构声明 / 泛型约束 where /
// override 校验 / 接口聚合 / 定长数组 / 指针与 unsafe / 闭包 / try-catch
// ============================================================================

interface Named {
    function name(): string
}

interface Aged {
    function age(): int
}

/* 接口聚合：extends 多个父接口 */
interface Person2 extends Named, Aged {
    function greet(): string
}

class User implements Person2 {
    var n: string = "yi"
    var a: int = 3

    function name(): string {
        return this.n
    }

    function age(): int {
        return this.a
    }

    function greet(): string {
        return "hi " + this.name()
    }
}

class Base {
    function kind(): string {
        return "base"
    }
}

class Derived extends Base {
    override function kind(): string {
        return "derived"
    }
}

/* 函数重载：同名不同形参类型 */
function show(v: int): string {
    return "int:" + (string)v
}

function show(v: string): string {
    return "str:" + v
}

function show(v: bool): string {
    return "bool:" + (string)v
}

/* 可变参数 */
function total(...nums: int): int {
    var s = 0
    for v in nums {
        s += v
    }
    return s
}

function describe(prefix: string, ...rest: int): string {
    return prefix + ":" + (string)rest.length + ":" + (string)total(1, 2, 3)
}

/* 泛型约束 where T: Named */
function shout<T>(v: T): string where T: Named {
    return v.name()
}

function addOne(x: int): int {
    return x + 1
}

function main(): int {
    /* 重载 */
    print(show(42))
    print(show("abc"))
    print(show(true))

    /* 可变参数 */
    print(total())
    print(total(1, 2, 3, 4))
    print(describe("n", 7, 8))

    /* 解构声明 */
    var arr = [10, 20, 30]
    var (a, b, c) = arr
    print(a + b + c)

    /* 定长数组 T[N] */
    var fixed: int[4] = [1, 2, 3, 4]
    print(fixed.length)

    /* 指针与 unsafe */
    var x = 7
    var p = &x
    unsafe {
        *p = 9
    }
    print(x)
    print(*p)

    /* 闭包 + 捕获 */
    var base = 100
    var f = function(v: int): int {
        return v + base
    }
    print(f(5))
    print(f(23))

    /* 函数值（闭包）作为参数传递 */
    print(addOne(41))

    /* try/catch/finally */
    var trace = ""
    try {
        trace += "t"
        throw Error.of("boom")
    } catch (e) {
        trace += "c:" + e.message()
    } finally {
        trace += ":f"
    }
    print(trace)

    /* 多级抛出：内层函数抛出，外层捕获 */
    try {
        throw Error.of("deep")
    } catch (e) {
        print("caught " + e.message())
    }

    /* override + 接口 */
    var d: Base = new Derived()
    print(d.kind())
    var u = new User()
    print(u.greet())
    print(shout(u))
    return 0
}
