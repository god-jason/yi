// 28 标准库 log：Logger 接口、DefaultLogger 实现、可替换的全局默认日志


import "log"
/* 自定义日志器：实现 Logger 的四个方法即可（这里把日志收集到数组里） */
class MemoryLogger {
    var lines: Vector<string>
    var level: log.LogLevel = log.LogLevel.DEBUG

    init() {
        this.lines = []
    }

    setLevel(level: log.LogLevel): void {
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
    var logger = new DefaultLogger("演示", log.LogLevel.DEBUG)
    logger.debug("调试信息")
    logger.info("普通信息")
    logger.warn("警告信息")
    logger.error("错误信息")

    logger.setLevel(log.LogLevel.WARN)
    logger.info("这条会被过滤")
    logger.warn("这条会显示")

    print("记录条数 " + (string)logger.count())
    print("最后一行 " + logger.lastLine())
    print("级别名(INFO) " + log.level_name(log.LogLevel.INFO))
    print("级别名(DEBUG) " + log.level_name(log.LogLevel.DEBUG))
    print("级别名(ERROR) " + log.level_name(log.LogLevel.ERROR))

    /* --- 2) 替换全局默认日志：log.info 等变参入口随之改道 */
    var mem = new MemoryLogger()
    log.set_default(mem)
    log.info("写进内存日志 %d", 1)
    log.warn("第二条 %s", "w")
    print("内存日志 " + (string)mem.count() + " 条，最后 " + mem.lines[1])

    /* --- 3) 复位：回到内置 DefaultLogger（tag=app，级别 INFO） */
    log.set_default(nil)
    log.info("回到默认日志")
    log.debug("默认级别下这条不显示")
}
