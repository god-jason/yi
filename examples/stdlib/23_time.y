// 23 标准库 time_ext：时间与格式化
function main(): void {
    var now = time_nowMs()
    print("now > 0 " + (string)(now > 0))
    print("date " + time_formatFull(now).length)
    print("dateOnly " + time_formatDate(now).length)
    print("clock " + time_formatClock(now).length)

    print("duration(1000) " + time_durationText(1000))
    print("duration(65000) " + time_durationText(65000))
    print("duration(3725000) " + time_durationText(3725000))

    print("clockText(3725) " + time_clockText(3725))
    print("toSeconds(2500) " + (string)time_toSeconds(2500))
    print("isLeapYear(2024) " + (string)time_isLeapYear(2024) +
          " isLeapYear(2023) " + (string)time_isLeapYear(2023))
    print("isLeapYear(2000) " + (string)time_isLeapYear(2000) +
          " isLeapYear(1900) " + (string)time_isLeapYear(1900))
    print("daysInMonth(2024,2) " + (string)time_daysInMonth(2024, 2))
    print("daysInMonth(2023,2) " + (string)time_daysInMonth(2023, 2))
    print("daysInMonth(2024,4) " + (string)time_daysInMonth(2024, 4))

    var start = time_nowMs()
    time_sleepMs(20)
    var cost = time_elapsedMs(start)
    /* sleep 的毫秒精度随系统调度波动，只输出固定文本，避免期望输出不稳定 */
    print("sleep done " + (string)(cost >= 0))

    var total = 0
    var i = 0
    while i < 100000 {
        total += i
        i += 1
    }
    print("bench 1 ok " + (string)(total > 0))
}
