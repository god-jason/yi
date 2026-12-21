// 23 标准库 time_ext：时间与格式化
function main(): void {
    var now = now_ms()
    print("now > 0 " + (string)(now > 0))
    print("date " + format_full(now).length)
    print("dateOnly " + format_date(now).length)
    print("clock " + format_clock(now).length)

    print("duration(1000) " + duration_ms_text(1000))
    print("duration(65000) " + duration_ms_text(65000))
    print("duration(3725000) " + duration_ms_text(3725000))

    print("clockText(3725) " + clock_text(3725))
    print("toSeconds(2500) " + (string)to_seconds(2500))
    print("isLeapYear(2024) " + (string)is_leap_year(2024) +
          " isLeapYear(2023) " + (string)is_leap_year(2023))
    print("isLeapYear(2000) " + (string)is_leap_year(2000) +
          " isLeapYear(1900) " + (string)is_leap_year(1900))
    print("daysInMonth(2024,2) " + (string)days_in_month(2024, 2))
    print("daysInMonth(2023,2) " + (string)days_in_month(2023, 2))
    print("daysInMonth(2024,4) " + (string)days_in_month(2024, 4))

    var start = now_ms()
    sleep_ms(20)
    var cost = elapsed_ms(start)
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
