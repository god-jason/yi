// ============================================================================
// YI 标准库 —— log
//
// Logger 是一个**接口**：任何实现了 debug/info/warn/error/setLevel 的类都可以
// 当作日志器使用（结构匹配，无需显式 implements）。
//
//   interface Logger
//   class DefaultLogger        // 分级过滤 + 历史记录（默认实现）
//   set_default(l) / default_logger()   // 替换 / 读取全局默认日志
//
// 便捷入口是**变参 any**（格式串 + 实参，转义规则同 printf）：
//   info("用户 %s 登录，耗时 %d ms", name, cost)
//   debug("x=%d y=%.2f", x, y)
//   warn / error 同理
//
// 名字不带包名前缀；方法名用 camelCase。
// ============================================================================

/* 格式化输出在 fmt 包（sprintf_va）：整包引入 */
import "fmt"

export enum LogLevel: int {
    DEBUG = 0
    INFO = 1
    WARN = 2
    ERROR = 3
}

export function level_name(lv: LogLevel): string {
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

/* 日志器接口：实现这些方法即可被 set_default 接受 */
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
    var historyLimit: int = 256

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
        var line = "[" + level_name(level) + "] " + this.tag + ": " + msg
        print(line)
        if this.entries.length >= this.historyLimit {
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
export var g_default_logger: Logger = nil

/* 惰性创建内置默认日志器 */
export function default_logger(): Logger {
    if g_default_logger == nil {
        g_default_logger = new DefaultLogger("app", LogLevel.INFO)
    }
    return g_default_logger
}

/* 替换全局默认日志；传 nil 复位为内置 DefaultLogger */
export function set_default(l: Logger): void {
    g_default_logger = l
}

export function set_level(level: LogLevel): void {
    default_logger().setLevel(level)
}

/* ------------------------------------------------------------ 变参入口 */

export function debug(format: string, ...args: string): void {
    default_logger().debug(fmt.sprintf_va(format, args))
}

export function info(format: string, ...args: string): void {
    default_logger().info(fmt.sprintf_va(format, args))
}

export function warn(format: string, ...args: string): void {
    default_logger().warn(fmt.sprintf_va(format, args))
}

export function error(format: string, ...args: string): void {
    default_logger().error(fmt.sprintf_va(format, args))
}
