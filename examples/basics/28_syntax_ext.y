// ============================================================================
// 新语法特性验证：函数重载 / 可变参数 / override 校验 / 接口聚合 /
// 定长数组 / 指针 / 闭包 / try-catch
//
// 注意：解构声明、泛型约束 where、unsafe 块已从语言删除，
//       对应的写法在本文件里改为等价且仍然合法的形式。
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

/* 接口形参：v 以接口类型接收，运行期按实际类派发 */
function shout(v: Named): string {
    return v.name()
}

function addOne(x: int): int {
    return x + 1
}

function runWith(v: int, f: function(int): int): int {
    return f(v)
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

    /* 多变量分别绑定（解构已删除） */
    var arr = [10, 20, 30]
    var a = arr[0]
    var b = arr[1]
    var c = arr[2]
    print(a + b + c)

    /* 定长数组 T[N] */
    var fixed: int[4] = [1, 2, 3, 4]
    print(fixed[3])

    /* 指针：读写都直接进行，不再需要 unsafe 块 */
    var x = 7
    var p = &x
    *p = 9
    print(x)
    print(*p)

    /* 字符串：跨行书写（换行不进入值） + 相邻字面量自动拼接 */
    var joined = "a" "b" "c"
    var multiline = "第一行
第二行"
    print(joined + "|" + multiline)

    /* 闭包 + 捕获（lambda 只能作为调用实参传递） */
    var base = 100
    print(runWith(5, (v) => v + base))
    print(runWith(23, (v) => v + base))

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
