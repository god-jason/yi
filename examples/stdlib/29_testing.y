// 29 标准库 testing：断言集合与汇总


import "core"
import "testing"

class Calculator {
    var memory: int = 0

    push(a: int, b: int): int {
        return a + b
    }

    div(a: int, b: int): int {
        if b == 0 {
            return -1
        }
        return a / b
    }

    remember(v: int) {
        this.memory = v
    }
}

function main() {
    var t = new testing.TestRun("calculator")
    var c = new Calculator()

    t.section("基本运算")
    t.expectInt(c.push(2, 3), 5, "加法")
    t.expectInt(c.push(-1, 1), 0, "加法归零")
    t.expectInt(c.div(10, 3), 3, "整除")
    t.expectInt(c.div(1, 0), -1, "除零保护")

    t.section("状态")
    c.remember(42)
    t.expectInt(c.memory, 42, "记忆值")
    t.expectTrue(c.memory > 0, "记忆值为正")
    t.expectFalse(c.memory == 0, "记忆值非零")

    t.section("字符串与浮点")
    t.expectStr(core.str_upper("yi"), "YI", "大写转换")
    t.expectContains("hello world", "world", "包含子串")
    t.expectFloat(1.0 / 3.0, 0.333, 0.01, "浮点容差")
    t.expectArrayInt(core.arr_sorted_ints([3, 1, 2]), [1, 2, 3], "排序结果")

    // 故意制造一次失败，演示失败信息格式
    t.expectInt(c.push(1, 1), 3, "故意失败")

    var ok = t.report()
    print("通过数 " + (string)t.passed + " 失败数 " + (string)t.failed)
    print("整体 " + (string)ok)
}
