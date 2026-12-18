// ============================================================================
// YI 标准库 —— log
// 分级日志：Logger 类 + LogLevel 枚举，输出到标准输出，并保留历史记录。
// 平台无关（Windows 优先验证）。
// ============================================================================

enum LogLevel: int {
    DEBUG = 0
    INFO = 1
    WARN = 2
    ERROR = 3
}

function log_levelName(lv: LogLevel): string {
    var v = (int)lv
    if v == 0 {
        return "DEBUG"
    }
    if v == 1 {
        return "INFO"
    }
    if v == 2 {
        return "WARN"
    }
    return "ERROR"
}

class Logger {
    var tag: string = ""
    var level: LogLevel = LogLevel.INFO
    var entries: Array<string>
    var history_limit: int = 256

    init(tag: string, level: LogLevel) {
        this.tag = tag
        this.level = level
        this.entries = []
    }

    setLevel(level: LogLevel): void {
        this.level = level
    }

    enabled(level: LogLevel): bool {
        return (int)level >= (int)this.level
    }

    write(level: LogLevel, msg: string): void {
        if !this.enabled(level) {
            return
        }
        var line = "[" + log_levelName(level) + "] " + this.tag + ": " + msg
        print(line)
        if this.entries.length >= this.history_limit {
            this.entries.remove(0)
        }
        this.entries.add(line)
    }

    debug(msg: string): void {
        this.write(LogLevel.DEBUG, msg)
    }

    info(msg: string): void {
        this.write(LogLevel.INFO, msg)
    }

    warn(msg: string): void {
        this.write(LogLevel.WARN, msg)
    }

    error(msg: string): void {
        this.write(LogLevel.ERROR, msg)
    }

    count(): int {
        return this.entries.length
    }

    lastLine(): string {
        if this.entries.length == 0 {
            return ""
        }
        return this.entries[this.entries.length - 1]
    }
}
