// ============================================================================
// YI 正式编译器 —— 诊断
// 统一错误/警告收集与输出，格式与初代编译器保持一致：
//   file:line:col: error[CODE]: message
// ============================================================================

class Diagnostic {
    var file: string = ""
    var line: int = 0
    var col: int = 0
    var code: string = ""
    var message: string = ""
    var severe: bool = true

    init(file: string, line: int, col: int, code: string, message: string, severe: bool) {
        this.file = file
        this.line = line
        this.col = col
        this.code = code
        this.message = message
        this.severe = severe
    }

    levelName(): string {
        if this.severe {
            return "error"
        }
        return "warning"
    }

    format(): string {
        return this.file + ":" + (string)this.line + ":" + (string)this.col + ": " +
               this.levelName() + "[" + this.code + "]: " + this.message
    }
}

class DiagBag {
    var items: Vector<Diagnostic>
    var errors: int = 0
    var warnings: int = 0

    init() {
        this.items = []
    }

    error(file: string, line: int, col: int, code: string, message: string): void {
        this.items.add(new Diagnostic(file, line, col, code, message, true))
        this.errors += 1
    }

    warn(file: string, line: int, col: int, code: string, message: string): void {
        this.items.add(new Diagnostic(file, line, col, code, message, false))
        this.warnings += 1
    }

    hasErrors(): bool {
        return this.errors > 0
    }

    count(): int {
        return this.items.length
    }

    /* 打印全部诊断；返回错误数 */
    emitAll(): int {
        for d in this.items {
            print(d.format())
        }
        return this.errors
    }

    summary(): string {
        return "错误 " + (string)this.errors + " 个，警告 " + (string)this.warnings + " 个"
    }
}
