// ============================================================================
// YI 标准库 —— testing
// 轻量测试辅助：不依赖异常，累计通过/失败并打印汇总。
// 配合 xxx_test.y 与 --test 使用：test "名字" { ... } 块由测试运行器调用。
// ============================================================================

class TestRun {
    var passed: int = 0
    var failed: int = 0
    var failures: Array<string>
    var label: string = ""

    init(label: string) {
        this.label = label
        this.failures = []
    }

    ok(what: string): void {
        this.passed += 1
    }

    bad(what: string): void {
        this.failed += 1
        this.failures.add(what)
        print("  失败: " + what)
    }

    expectTrue(cond: bool, what: string): void {
        if cond {
            this.ok(what)
        } else {
            this.bad(what)
        }
    }

    expectFalse(cond: bool, what: string): void {
        this.expectTrue(!cond, what)
    }

    expectInt(actual: int, expected: int, what: string): void {
        if actual == expected {
            this.ok(what)
        } else {
            this.bad(what + "（期望 " + (string)expected + "，实际 " + (string)actual + "）")
        }
    }

    expectStr(actual: string, expected: string, what: string): void {
        if actual == expected {
            this.ok(what)
        } else {
            this.bad(what + "（期望 '" + expected + "'，实际 '" + actual + "'）")
        }
    }

    expectContains(text: string, needle: string, what: string): void {
        if text.contains(needle) {
            this.ok(what)
        } else {
            this.bad(what + "（'" + text + "' 不含 '" + needle + "'）")
        }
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
