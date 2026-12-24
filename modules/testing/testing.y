// ============================================================================
// YI 标准库 —— testing
// 轻量测试辅助：不依赖异常，累计通过/失败并打印汇总。
// 配合 xxx_test.y 与 --test 使用：test "名字" { ... } 块由测试运行器调用。
// ============================================================================

import "strconv"
import "os"

/* 整数数组 -> "a,b,c"（断言失败信息用，本模块自包含） */
export function test_join_ints(xs: Vector<int>): string {
    var out = ""
    var i = 0
    while i < xs.length {
        if i > 0 {
            out = out + ","
        }
        out = out + (string)xs[i]
        i += 1
    }
    return out
}

export class TestRun {
    var passed: int = 0
    var failed: int = 0
    var failures: Vector<string>
    var label: string = ""

    init(label: string) {
        this.label = label
        this.failures = []
    }

    ok(what: string) {
        this.passed += 1
    }

    bad(what: string) {
        this.failed += 1
        this.failures.push(what)
        print("  失败: " + what)
    }

    expectTrue(cond: bool, what: string) {
        if cond {
            this.ok(what)
        } else {
            this.bad(what)
        }
    }

    expectFalse(cond: bool, what: string) {
        this.expectTrue(!cond, what)
    }

    expectInt(actual: int, expected: int, what: string) {
        if actual == expected {
            this.ok(what)
        } else {
            this.bad(what + "（期望 " + (string)expected + "，实际 " + (string)actual + "）")
        }
    }

    expectStr(actual: string, expected: string, what: string) {
        if actual == expected {
            this.ok(what)
        } else {
            this.bad(what + "（期望 '" + expected + "'，实际 '" + actual + "'）")
        }
    }

    expectContains(text: string, needle: string, what: string) {
        if text.contains(needle) {
            this.ok(what)
        } else {
            this.bad(what + "（'" + text + "' 不含 '" + needle + "'）")
        }
    }

    expectFloat(actual: float64, expected: float64, eps: float64, what: string) {
        var d = actual - expected
        if d < 0.0 {
            d = -d
        }
        if d <= eps {
            this.ok(what)
        } else {
            this.bad(what + "（期望 " + (string)expected + "，实际 " + (string)actual + "）")
        }
    }

    expectArrayInt(actual: Vector<int>, expected: Vector<int>, what: string) {
        var same = actual.length == expected.length
        if same {
            var i = 0
            while i < actual.length {
                if actual[i] != expected[i] {
                    same = false
                    break
                }
                i += 1
            }
        }
        if same {
            this.ok(what)
        } else {
            this.bad(what + "（期望 " + test_join_ints(expected) + "，实际 " +
                     test_join_ints(actual) + "）")
        }
    }

    section(title: string) {
        print("== " + title + " ==")
    }

    total(): int {
        return this.passed + this.failed
    }

    /* 打印汇总；全通过返回 true */
    report(): bool {
        print(this.label + "：通过 " + (string)this.passed + "，失败 " + (string)this.failed)
        var i = 0
        while i < this.failures.length {
            print("  - " + this.failures[i])
            i += 1
        }
        return this.failed == 0
    }
}

/* ---------------------------------------------------- 运行器入口
 * 原 runtime/rt_test.y 的测试运行器并入本包（runtime 不再带测试框架）。 */

export var g_test_total: int = 0
export var g_test_done: int = 0

export function test_begin(total: int) {
    g_test_total = total
    g_test_done = 0
    os.write_stdout("运行测试 ")
    os.write_stdout(strconv.itoa(total))
    os.write_stdout(" 个")
    println()
}

export function test_step() {
    g_test_done += 1
    os.write_stdout(".")
}

export function test_end() {
    println()
    os.write_stdout("通过 ")
    os.write_stdout(strconv.itoa(g_test_done))
    os.write_stdout(" 个测试")
    println()
}
