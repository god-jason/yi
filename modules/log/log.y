// ============================================================================
// YI 标准库 —— log
//
// Logger 是一个**接口**：任何实现了 debug/info/warn/error/setLevel 的类都可以
// 当作日志器使用（结构匹配，无需显式 implements）。
//
//   interface Logger
//   class DefaultLogger implements Logger   // 分级过滤 + 历史记录（默认实现）
//   log_set_default(l) / log_default()       // 替换 / 读取全局默认日志
//   log_debug/log_info/log_warn/log_error   // 便捷入口（走全局默认日志）
//
// 用户可替换默认日志：
//   log_set_default(new FileLogger(...))     // 自定义实现
//   log_set_default(nil)                     // 复位为默认实现
// ============================================================================

export enum LogLevel: int {
    DEBUG = 0
    INFO = 1
    WARN = 2
    ERROR = 3
}

export function log_level_name(lv: LogLevel): string {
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

/* 日志器接口：实现这些方法即可被 log_set_default 接受 */
export interface Logger {
    debug(msg: string): void
    info(msg: string): void
    warn(msg: string): void
    error(msg: string): void
    setLevel(level: LogLevel): void
}

/* 默认实现：按级别过滤，输出到标准输出并保留最近若干条历史 */
export class DefaultLogger {
    var tag: string = ""
    var level: LogLevel = LogLevel.INFO
    var entries: Vector<string>
    var history_limit: int = 256

    init(tag: string, level: LogLevel) {
        this.tag = tag
        this.level = level
        this.entries = []
    }

    setLevel(level: LogLevel): void {
        this.level = level
    }

    levelOf(): LogLevel {
        return this.level
    }

    enabled(level: LogLevel): bool {
        return (int)level >= (int)this.level
    }

    write(level: LogLevel, msg: string): void {
        if !this.enabled(level) {
            return
        }
        var line = "[" + log_level_name(level) + "] " + this.tag + ": " + msg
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

/* ------------------------------------------------------------ 全局默认日志 */

/* 当前默认日志器（nil 表示使用内置 DefaultLogger） */
export var g_log_default: Logger = nil

/* 惰性创建内置默认日志器 */
export function log_default(): Logger {
    if g_log_default == nil {
        g_log_default = new DefaultLogger("app", LogLevel.INFO)
    }
    return g_log_default
}

/* 替换全局默认日志；传 nil 复位为内置 DefaultLogger */
export function log_set_default(l: Logger): void {
    g_log_default = l
}

/* 便捷入口：统一走全局默认日志 */
export function log_debug(msg: string): void {
    log_default().debug(msg)
}

export function log_info(msg: string): void {
    log_default().info(msg)
}

export function log_warn(msg: string): void {
    log_default().warn(msg)
}

export function log_error(msg: string): void {
    log_default().error(msg)
}

export function log_set_level(level: LogLevel): void {
    log_default().setLevel(level)
}
