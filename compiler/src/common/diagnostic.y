// ============================================================================
// compiler / common —— 诊断（错误 / 警告 / 提示）
//
// 设计：
//   * Diagnostic      单条诊断（位置、级别、稳定错误码、消息）
//   * DiagnosticSink  诊断接收器接口，所有阶段只依赖这个接口
//   * DiagnosticBag   默认实现：顺序收集、计数、统一输出到 stderr
//
// 为什么单独抽接口：
//   前端、语义、优化、后端都要报错。如果各层各自 print，输出顺序与去重无法统一，
//   也无法做"收集全部错误再一次性输出"。统一走 DiagnosticSink 后：
//   * 错误码稳定（P/L/S/M/B 前缀区分阶段），可被测试与文档引用；
//   * 单元测试可以注入"静默收集器"统计诊断而不打印。
//
// 输出格式与既有编译器保持一致：file:line:col: error[CODE]: message
// ============================================================================

import "os"

enum DiagnosticSeverity: int {
    DsNote = 0,
    DsWarning = 1,
    DsError = 2
}

class Diagnostic {
    var filePath: string = ""
    var line: int = 1
    var column: int = 1
    var severity: int = DiagnosticSeverity.DsError
    var code: string = ""
    var message: string = ""

    init(file_path: string, line: int, column: int, severity: int, code: string, message: string) {
        this.filePath = file_path
        this.line = line
        this.column = column
        this.severity = severity
        this.code = code
        this.message = message
    }

    levelName(): string {
        if this.severity == DiagnosticSeverity.DsError {
            return "error"
        }
        if this.severity == DiagnosticSeverity.DsWarning {
            return "warning"
        }
        return "note"
    }

    format(): string {
        return this.filePath + ":" + (string)this.line + ":" + (string)this.column + ": " +
               this.levelName() + "[" + this.code + "]: " + this.message
    }
}

/* 所有阶段共用的诊断入口。实现方可以是收集器、过滤打印器或测试替身。 */
interface DiagnosticSink {
    report(file_path: string, line: int, column: int, severity: int, code: string, message: string): void
    error(file_path: string, line: int, column: int, code: string, message: string): void
    warning(file_path: string, line: int, column: int, code: string, message: string): void
    note(file_path: string, line: int, column: int, code: string, message: string): void
    errorCount(): int
    warningCount(): int
    hasErrors(): bool
    emitAll(): int
}

class DiagnosticBag implements DiagnosticSink {
    var items: Vector<Diagnostic> = []
    var errors: int = 0
    var warnings: int = 0
    /* 为 true 时不打印，只收集（测试与 --quiet 使用） */
    var silent: bool = false

    init() {
        this.items = []
        this.errors = 0
        this.warnings = 0
        this.silent = false
    }

    report(file_path: string, line: int, column: int, severity: int, code: string, message: string): void {
        this.items.add(new Diagnostic(file_path, line, column, severity, code, message))
        if severity == DiagnosticSeverity.DsError {
            this.errors += 1
        } else if severity == DiagnosticSeverity.DsWarning {
            this.warnings += 1
        }
    }

    error(file_path: string, line: int, column: int, code: string, message: string): void {
        this.report(file_path, line, column, DiagnosticSeverity.DsError, code, message)
    }

    warning(file_path: string, line: int, column: int, code: string, message: string): void {
        this.report(file_path, line, column, DiagnosticSeverity.DsWarning, code, message)
    }

    note(file_path: string, line: int, column: int, code: string, message: string): void {
        this.report(file_path, line, column, DiagnosticSeverity.DsNote, code, message)
    }

    errorCount(): int {
        return this.errors
    }

    warningCount(): int {
        return this.warnings
    }

    hasErrors(): bool {
        return this.errors > 0
    }

    count(): int {
        return this.items.length
    }

    /* 输出全部诊断（stderr），返回错误数。 */
    emitAll(): int {
        if !this.silent {
            for item in this.items {
                os.write_stderr(item.format() + "\n")
            }
        }
        return this.errors
    }

    summary(): string {
        return "错误 " + (string)this.errors + " 个，警告 " + (string)this.warnings + " 个"
    }

    /* 编译结束时主动断开引用，配合 ARC 及时归还内存。 */
    clear(): void {
        /* releaseAll：诊断项持有文件路径/消息字符串，收尾时要真正减引用 */
        this.items.releaseAll()
        this.errors = 0
        this.warnings = 0
    }
}

/* 只统计不保存的诊断实现：用于"试探性解析"（例如判断某段语法能否成立）。 */
class CountingDiagnosticSink implements DiagnosticSink {
    var errors: int = 0
    var warnings: int = 0

    report(file_path: string, line: int, column: int, severity: int, code: string, message: string): void {
        if severity == DiagnosticSeverity.DsError {
            this.errors += 1
        } else if severity == DiagnosticSeverity.DsWarning {
            this.warnings += 1
        }
    }

    error(file_path: string, line: int, column: int, code: string, message: string): void {
        this.errors += 1
    }

    warning(file_path: string, line: int, column: int, code: string, message: string): void {
        this.warnings += 1
    }

    note(file_path: string, line: int, column: int, code: string, message: string): void {
    }

    errorCount(): int {
        return this.errors
    }

    warningCount(): int {
        return this.warnings
    }

    hasErrors(): bool {
        return this.errors > 0
    }

    emitAll(): int {
        return this.errors
    }
}
