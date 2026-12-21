// 28 标准库 log：Logger 接口、DefaultLogger 实现、可替换的全局默认日志
/* 自定义日志器：实现 Logger 的四个方法即可（这里把日志收集到数组里） */
class MemoryLogger {
    var lines: Vector<string>
    var level: LogLevel = LogLevel.DEBUG

    init() {
        this.lines = []
    }

    setLevel(level: LogLevel): void {
        this.level = level
    }

    push(kind: string, msg: string): void {
        this.lines.add(kind + "|" + msg)
    }

    debug(msg: string): void {
        this.push("D", msg)
    }

    info(msg: string): void {
        this.push("I", msg)
    }

    warn(msg: string): void {
        this.push("W", msg)
    }

    error(msg: string): void {
        this.push("E", msg)
    }

    count(): int {
        return this.lines.length
    }
}

function main(): void {
    /* --- 1) DefaultLogger：分级过滤 + 历史 */
    var logger = new DefaultLogger("演示", LogLevel.DEBUG)
    logger.debug("调试信息")
    logger.info("普通信息")
    logger.warn("警告信息")
    logger.error("错误信息")

    logger.setLevel(LogLevel.WARN)
    logger.info("这条会被过滤")
    logger.warn("这条会显示")

    print("记录条数 " + (string)logger.count())
    print("最后一行 " + logger.lastLine())
    print("级别名(INFO) " + log_level_name(LogLevel.INFO))
    print("级别名(DEBUG) " + log_level_name(LogLevel.DEBUG))
    print("级别名(ERROR) " + log_level_name(LogLevel.ERROR))

    /* --- 2) 替换全局默认日志：log_info 等入口随之改道 */
    var mem = new MemoryLogger()
    log_set_default(mem)
    log_info("写进内存日志")
    log_warn("第二条")
    print("内存日志 " + (string)mem.count() + " 条，最后 " + mem.lines[1])

    /* --- 3) 复位：回到内置 DefaultLogger（tag=app，级别 INFO） */
    log_set_default(nil)
    log_info("回到默认日志")
    log_debug("默认级别下这条不显示")
}
