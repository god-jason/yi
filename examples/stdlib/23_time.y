// 23 标准库 time_ext：时间与格式化


import "time"

function main(): void {
    var now = time.now_ms()
    print("now > 0 " + (string)(now > 0))
    print("date " + time.format_full(now).length)
    print("dateOnly " + time.format_date(now).length)
    print("clock " + time.format_clock(now).length)

    print("duration(1000) " + time.duration_ms_text(1000))
    print("duration(65000) " + time.duration_ms_text(65000))
    print("duration(3725000) " + time.duration_ms_text(3725000))

    print("clockText(3725) " + time.clock_text(3725))
    print("toSeconds(2500) " + (string)time.to_seconds(2500))
    print("isLeapYear(2024) " + (string)time.is_leap_year(2024) +
          " isLeapYear(2023) " + (string)time.is_leap_year(2023))
    print("isLeapYear(2000) " + (string)time.is_leap_year(2000) +
          " isLeapYear(1900) " + (string)time.is_leap_year(1900))
    print("daysInMonth(2024,2) " + (string)time.days_in_month(2024, 2))
    print("daysInMonth(2023,2) " + (string)time.days_in_month(2023, 2))
    print("daysInMonth(2024,4) " + (string)time.days_in_month(2024, 4))

    var start = time.now_ms()
    time.sleep_ms(20)
    var cost = time.elapsed_ms(start)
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
