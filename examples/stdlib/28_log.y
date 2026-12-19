// 28 标准库 log：日志级别与 Logger
function main(): void {
    var logger = new Logger("演示", LogLevel.DEBUG)

    logger.debug("调试信息")
    logger.info("普通信息")
    logger.warn("警告信息")
    logger.error("错误信息")

    logger.setLevel(LogLevel.WARN)
    logger.info("这条会被过滤")
    logger.warn("这条会显示")

    print("记录条数 " + (string)logger.count())
    print("最后一行 " + logger.lastLine())
    print("级别名(INFO) " + log_levelName(LogLevel.INFO))
    print("级别名(DEBUG) " + log_levelName(LogLevel.DEBUG))
    print("级别名(ERROR) " + log_levelName(LogLevel.ERROR))
}
